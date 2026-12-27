@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-24) Switching to a Space on its Agents side with no project open shows the chat it had last, else a new one
/// (it used to be the Space's web page beside the list of chats).
extension AgentPaneE2ETests {
    /// The window's Space (with a page, Tabs side) and a second one of the same profile; both put back when the test ends.
    private func twoSpaces(_ controller: BrowserWindowController) async throws -> (first: UUID, second: UUID) {
        let first = controller.currentSpace
        let second = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Arrival"), theme: .blue,
                                                          profileID: first.profileID)
        SwipeHooks.apply(.slideWarming)
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.spaceSlide.finishNow()
                SwipeHooks.resetAll()
                for id in [first.id, second.id] { ProjectSides.set(.tabs, for: id) }
                controller.switchToSpace(first.id)
                try? controller.workspace.deleteSpace(second.id)
            }
        }
        AereProjects.setOpenProject(nil, in: first.id)
        ProjectSides.set(.tabs, for: first.id)
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let loaded = await waitUntil(timeout: 5) { AereProjects.isLoaded }
        XCTAssertTrue(loaded)
        return (first.id, second.id)
    }

    /// A chat that was talked in, on the current Space's Agents side.
    private func talkOnAgentsSide(_ controller: BrowserWindowController, _ window: NSWindow, _ text: String) async throws -> AgentPaneChat {
        let panes = controller.agentPaneController
        if controller.projectSide != .agents { controller.setProjectSide(.agents) }
        panes.openForNewChat(animated: false)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        try await paneSend(text, controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        return try XCTUnwrap(panes.chat)
    }

    private func litChats(_ controller: BrowserWindowController) -> [String] {
        controller.rootView.sidebar.projectSection.model?.chats.filter(\.isSelected).map(\.title) ?? []
    }

    func testASpaceOnItsAgentsSideShowsItsLastChat() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let firstChat = try await talkOnAgentsSide(controller, window, "Plan my trip")
        controller.switchToSpace(second)
        let secondChat = try await talkOnAgentsSide(controller, window, "Fix the login")
        XCTAssertFalse(firstChat === secondChat)

        // Without a slide, on the next turn; each Space has its own chat, lit in the list.
        controller.switchToSpace(first)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(controller.isShowingAgentChat && controller.showsProjectDesk, "a chat fills the window, not the web page")
        XCTAssertTrue(panes.chat === firstChat, "the chat this Space had last")
        XCTAssertEqual(litChats(controller), ["Plan my trip"])

        // With a slide: a picture of the chat comes in, and the chat itself is there in the landing frame.
        controller.switchToSpace(second, animated: true)
        XCTAssertTrue(controller.rootView.container.spacePreviewBorrowed is NSImageView, "a picture of the chat, no web page")
        controller.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(controller.currentSpaceID, second)
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === secondChat, "in the landing frame")
        XCTAssertEqual(litChats(controller), ["Fix the login"])

        // A chat closed since doesn't come back.
        panes.closeChat(firstChat, ask: false)
        controller.switchToSpace(first)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat?.isNewChat == true, "a new chat instead")
    }

    func testASpaceNewToItsAgentsSideShowsANewChat() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let chat = try await talkOnAgentsSide(controller, window, "Plan my trip")
        ProjectSides.set(.agents, for: second)

        controller.switchToSpace(second)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertTrue(controller.isShowingAgentChat && controller.showsProjectDesk)
        XCTAssertTrue(panes.chat?.isNewChat == true, "a new chat, not the other Space's")
        XCTAssertTrue(litChats(controller).isEmpty)

        controller.switchToSpace(first)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(panes.chat === chat)
        // The Tabs side is as before.
        controller.setProjectSide(.tabs)
        controller.switchToSpace(second)
        controller.switchToSpace(first)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(controller.isShowingAgentChat, "a Space on its Tabs side shows its tab")
    }

    /// Bug class (2026-12-27, review): the view went with its menu open, the menu still counted as open, and its button did
    /// nothing in the next view.
    func testAMenuLeftOpenOpensAgainAfterTheTabsSide() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (_, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        controller.switchToSpace(second)
        let chat = try await talkOnAgentsSide(controller, window, "Fix the login")
        try paneOpenMenu("model", in: window)
        XCTAssertEqual(panes.openMenuName, "model")
        controller.flipProjectSide()
        XCTAssertEqual(controller.projectSide, .tabs)
        XCTAssertNil(panes.openMenuName)
        controller.flipProjectSide()
        _ = await waitUntil(timeout: 3) { controller.showsProjectDesk && panes.chat === chat }
        window.layoutIfNeeded()
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.menu", in: window))
        try paneOpenMenu("model", in: window)
        XCTAssertEqual(panes.openMenuName, "model")
        panes.view?.closeMenu()
    }

    func testAChatBesideAPageComesBackAfterAnotherSpacesAgentsSide() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        controller.switchToSpace(second)
        let there = try await talkOnAgentsSide(controller, window, "Fix the login")
        controller.switchToSpace(first)
        XCTAssertTrue(panePressShortcut(in: window))
        panes.openForNewChat(animated: false)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        try await paneSend("Sum up this page", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let beside = try XCTUnwrap(panes.chat)
        XCTAssertFalse(beside === there)
        XCTAssertFalse(panes.isInTab, "beside the page")

        controller.switchToSpace(second)
        _ = await waitUntil(timeout: 3) { controller.showsProjectDesk }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there, "that Space's own chat")
        // ⌘J and back: the Space's chat again, not the one beside the page.
        controller.flipProjectSide()
        XCTAssertTrue(!panes.isInTab && panes.chat === beside)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there)
        // Its × puts it away as ⌘J does.
        panes.putAway(animated: false)
        XCTAssertEqual(controller.projectSide, .tabs)
        XCTAssertTrue(panes.isOpen && !panes.isInTab && panes.chat === beside)
        // Closed beside the page as well: ⌘J still has the Space's own.
        panes.putAway(animated: false)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there)
        controller.flipProjectSide()
        XCTAssertTrue(panePressShortcut(in: window))
        // Straight from one Space's Agents side to the other Space's page.
        controller.switchToSpace(first)
        panes.select(beside)
        ProjectSides.set(.agents, for: second)
        controller.switchToSpace(second)
        _ = await waitUntil(timeout: 3) { controller.showsProjectDesk }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there)
        controller.switchToSpace(first)
        XCTAssertTrue(panes.isOpen && !panes.isInTab, "beside the page again")
        XCTAssertTrue(panes.chat === beside, "with the chat that was there")
    }

    func testCommandJShowsTheSpacesOwnChat() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let mine = try await talkOnAgentsSide(controller, window, "Plan my trip")
        controller.flipProjectSide()
        controller.switchToSpace(second)
        // The first ⌘J of a Space: a new chat, not the other Space's.
        controller.flipProjectSide()
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat?.isNewChat == true)
        let there = try await talkOnAgentsSide(controller, window, "Fix the login")

        controller.switchToSpace(first)
        XCTAssertFalse(controller.isShowingAgentChat)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === mine, "this Space's chat, not the one shown last")
        XCTAssertEqual(litChats(controller), ["Plan my trip"])
        controller.flipProjectSide()

        // A chat beside a page goes over to the Agents side, also once it was put away.
        XCTAssertTrue(panePressShortcut(in: window))
        panes.select(there)
        XCTAssertFalse(panes.isInTab)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there)
        controller.flipProjectSide()
        panes.putAway(animated: false)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there)

        // Words not sent in a new chat come first.
        controller.flipProjectSide()
        XCTAssertTrue(panePressShortcut(in: window))
        panes.openForNewChat(animated: false)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("Book a table", in: window)
        panes.putAway(animated: false)
        controller.flipProjectSide()
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertEqual(panes.view?.composer.string, "Book a table")
    }

    /// A new chat beside the page (the pane opens for it) that was talked in.
    private func talkBesideThePage(_ controller: BrowserWindowController, _ window: NSWindow, _ text: String) async throws -> AgentPaneChat {
        let panes = controller.agentPaneController
        if !panes.isOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        panes.openForNewChat(animated: false)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        try await paneSend(text, controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertFalse(panes.isInTab, "beside the page")
        return try XCTUnwrap(panes.chat)
    }

    func testClosingAChatNeverBringsAnotherSpacesChat() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let mine = try await talkOnAgentsSide(controller, window, "Plan my trip")
        controller.flipProjectSide()
        controller.switchToSpace(second)
        controller.openTab(url: fixtureURL("/pane/page"))
        let beside = try await talkBesideThePage(controller, window, "Sum up this page")
        XCTAssertFalse(beside === mine)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === beside)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat?.isNewChat == true, "a new chat, not the other Space's")
        XCTAssertTrue(panes.chats.contains { $0 === mine }, "that one goes on")

        // With another chat of this Space, that one shows.
        let one = try await talkOnAgentsSide(controller, window, "Fix the login")
        controller.switchToSpace(first)
        _ = try await talkOnAgentsSide(controller, window, "Book a table")
        controller.switchToSpace(second)
        // (Beside the page it is there at once; the Agents side comes up on the next turn.)
        _ = await waitUntil(timeout: 3) { controller.showsProjectDesk }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === one)
        let last = try await talkOnAgentsSide(controller, window, "Fix the logout")
        XCTAssertFalse(last === one)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        _ = await waitUntil(timeout: 5) { panes.chat === one }
        XCTAssertTrue(panes.chat === one)
    }

    /// Closed beside a page, a chat gives way to any other of the window: that one doesn't become this Space's by it.
    func testAChatThatComesUpByItselfStaysItsOwnSpaces() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (_, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let mine = try await talkOnAgentsSide(controller, window, "Plan my trip")
        controller.flipProjectSide()
        XCTAssertTrue(panePressShortcut(in: window))
        controller.switchToSpace(second)
        controller.openTab(url: fixtureURL("/pane/page"))
        XCTAssertTrue(!panes.isInTab && panes.chat === mine)
        _ = try await talkBesideThePage(controller, window, "Sum up this page")
        panes.endChat()
        XCTAssertTrue(!panes.isInTab && panes.chat === mine)
        controller.flipProjectSide()
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertTrue(controller.showsProjectDesk && panes.chat?.isNewChat == true, "a new chat, not the other Space's")
    }

    func testCommandJLeavesAChatThatCameAlongBesideThePage() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        controller.switchToSpace(second)
        let there = try await talkOnAgentsSide(controller, window, "Fix the login")
        controller.flipProjectSide()
        controller.switchToSpace(first)
        let beside = try await talkBesideThePage(controller, window, "Sum up this page")

        // The pane is the window's: its chat comes along beside the other Space's page, but isn't that Space's.
        controller.switchToSpace(second)
        XCTAssertTrue(!panes.isInTab && panes.chat === beside)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === there, "this Space's own chat")
        controller.flipProjectSide()
        XCTAssertTrue(!panes.isInTab && panes.chat === beside)
        // Written to here, it goes over.
        try await paneSend("And this one", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === beside)
    }

    func testAChatBesideAPageIsItsSpacesLastOneWhenTheSpaceIsLeft() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let (first, second) = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let mine = try await talkBesideThePage(controller, window, "Sum up this page")
        // The pane stays open over the switch; in the other Space it is closed, opened and used for another chat.
        controller.switchToSpace(second)
        XCTAssertTrue(!panes.isInTab && panes.chat === mine)
        panes.putAway(animated: false)
        let other = try await talkBesideThePage(controller, window, "Fix the login")
        XCTAssertFalse(other === mine)

        controller.switchToSpace(first)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === mine, "this Space's own chat, not a new one")
        controller.flipProjectSide()
        controller.switchToSpace(second)
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === other)
    }

    func testClosingTheChatThatFillsTheWindowShowsTheTabsSide() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await twoSpaces(controller)
        let panes = controller.agentPaneController
        let chat = try await talkOnAgentsSide(controller, window, "Plan my trip")
        panes.putAway(animated: false)
        XCTAssertFalse(panes.isOpen || controller.isShowingAgentChat)
        XCTAssertEqual(controller.projectSide, .tabs, "the sidebar lists the page that shows")
        controller.flipProjectSide()
        XCTAssertTrue(controller.showsProjectDesk && panes.chat === chat)
    }

    func testALinkFromAnotherAppOpenedInASpaceOnItsAgentsSideShowsThePage() async throws {
        _ = paneRig()
        let (controller, _) = try paneWindow()
        let (_, second) = try await twoSpaces(controller)
        ProjectSides.set(.agents, for: second)
        let plane = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/pane/page"), spaceID: second))
        XCTAssertTrue(plane.promote() === controller)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.currentSpaceID, second)
        XCTAssertFalse(controller.isShowingAgentChat)
        XCTAssertEqual(controller.projectSide, .tabs, "the sidebar lists the page that shows")
    }

    func testALinkOpenedInASpaceOnItsAgentsSideShowsThePage() async throws {
        _ = paneRig()
        let (controller, _) = try paneWindow()
        let (_, second) = try await twoSpaces(controller)
        ProjectSides.set(.agents, for: second)
        controller.switchToSpace(second)
        controller.openTab(url: fixtureURL("/pane/page"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(controller.isShowingAgentChat, "the page that was asked for shows")
        XCTAssertEqual(controller.projectSide, .tabs)
    }

    /// Bug class (play-test, 2026-12-25): "Deleted …, Undo" lay over the lower half of the message box of a chat that fills the window.
    func testTheUndoToastsStandAboveTheMessageBox() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await twoSpaces(controller)
        _ = try await talkOnAgentsSide(controller, window, "Plan my trip")
        XCTAssertTrue(controller.isShowingAgentChat)
        window.layoutIfNeeded()
        let toasts = ["Deleted “One”", "Deleted “Two”"].map { controller.showUndoToast($0) { true } }
        defer { toasts.forEach { $0.removeFromSuperview() } }
        let box = try XCTUnwrap(controller.chatControlsOnCard.max { $0.minY < $1.minY })
        XCTAssertFalse(toasts.contains { $0.frame.intersects(box) }, "\(toasts.map(\.frame)), the box \(box)")
        XCTAssertEqual(toasts[0].frame.maxY, box.minY - 10, accuracy: 1)
        XCTAssertFalse(toasts[0].frame.intersects(toasts[1].frame), "one above the other")

        // Over a page they are at its bottom, as ever.
        controller.setProjectSide(.tabs)
        _ = await waitUntil(timeout: 3) { !controller.isShowingAgentChat }
        toasts.forEach { $0.removeFromSuperview() }
        let over = controller.showUndoToast("Deleted “Three”") { true }
        defer { over.removeFromSuperview() }
        let card = controller.rootView.container.convert(controller.rootView.container.cardRect, to: controller.rootView)
        XCTAssertEqual(over.frame.maxY, card.maxY - 16, accuracy: 1)
    }
}
