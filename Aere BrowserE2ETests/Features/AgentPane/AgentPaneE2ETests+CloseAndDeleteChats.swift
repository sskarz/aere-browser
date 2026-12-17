@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-16, "deleting and closing agent chats") A chat outside projects on the Agents side: ⌘W (and its row's
/// "Close Chat") closes it out of the sidebar's Chats without deleting anything, ⇧⌘T brings it back; "Delete Chat…" on
/// its row takes it out with 8 s to undo, then the agent deletes it from its own history (or the window says it can't).
/// (2026-12-16, simpler chat header) The pane has no chat strip, so no × that only made another box ("Antigravity 2").
extension AgentPaneE2ETests {
    /// The current Space on its Agents side with no project open, put back when the test ends.
    private func plainAgentsSide(_ controller: BrowserWindowController) {
        let space = controller.currentSpace.id
        addTeardownBlock {
            MainActor.assumeIsolated {
                BrowserWindowController.testChatDeleteAnswer = nil
                if controller.projectSide == .agents { controller.setProjectSide(.tabs) }
                ProjectSides.set(.tabs, for: space)
            }
        }
        AereProjects.setOpenProject(nil, in: space)
        controller.setProjectSide(.agents)
    }

    /// A plain chat on the Agents side that was talked in (so the agent has it on disk); its session id.
    private func talkedInChat(_ controller: BrowserWindowController, _ window: NSWindow, _ text: String) async throws -> (AgentPaneChat, String) {
        let panes = controller.agentPaneController
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        try await paneSend(text, controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(panes.chat)
        return (chat, try XCTUnwrap(chat.agentSessionID))
    }

    private func listed(_ controller: BrowserWindowController, _ title: String) -> Bool {
        controller.rootView.sidebar.projectSection.model?.chats.contains { $0.title == title } ?? false
    }

    private func chatRow(_ controller: BrowserWindowController, _ title: String) throws -> ProjectSectionModel.ChatRow {
        try XCTUnwrap(controller.rootView.sidebar.projectSection.model?.chats.first { $0.title == title }, "no row \(title)")
    }

    func testCommandWClosesAPlainChatOutOfTheListAndShiftCommandTBringsItBack() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let panes = controller.agentPaneController
        let (chat, sessionID) = try await talkedInChat(controller, window, "Plan my trip")
        XCTAssertTrue(panes.isDesk)
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Plan my trip") }
        XCTAssertTrue(listed(controller, "Plan my trip"), "an open chat is under Chats")

        // ⌘W (a real key): the chat ends and leaves Chats; nothing is deleted.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        _ = await waitUntil(timeout: 3) { chat.phase == .closed }
        XCTAssertEqual(chat.phase, .closed, "⌘W closed the chat")
        _ = await waitUntil(timeout: 3) { !self.listed(controller, "Plan my trip") }
        XCTAssertFalse(listed(controller, "Plan my trip"), "it left the sidebar's Chats (not even as a recent one)")
        XCTAssertTrue(AgentPaneClosedChats.contains(sessionID))
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID }, "not deleted: the new chat's Recent has it")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty, "the agent was asked to delete nothing")
        XCTAssertEqual(controller.projectSide, .agents, "still on the Agents side")
        XCTAssertTrue(panes.chat == nil || panes.chat?.isNewChat == true, "a new chat shows")

        // ⇧⌘T on the Agents side: the chat comes back where it left off.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "T", modifierFlags: [.command, .shift], in: window))
        _ = await waitUntil(timeout: 5) { panes.chat?.agentSessionID == sessionID && panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.agentSessionID, sessionID, "the same session reopened")
        XCTAssertFalse(AgentPaneClosedChats.contains(sessionID), "opened again, it is one of the Chats again")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Plan my trip") }
        XCTAssertTrue(listed(controller, "Plan my trip"))

        // Closed again, then deleted (Undo time over): ⇧⌘T never brings a deleted chat back.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        _ = await waitUntil(timeout: 3) { panes.chat?.agentSessionID != sessionID }
        XCTAssertEqual(controller.closedAgentChats.last?.sessionID, sessionID)
        AgentChatRemoval.testAgentDelete = { _, _ in .deleted }
        let key = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: sessionID, title: "Plan my trip",
                                                       profileID: controller.currentSpace.profileID, open: nil, in: controller))
        AgentChatRemoval.finish(key, askAgent: false)
        XCTAssertFalse(controller.reopenClosedAgentChat(), "a deleted chat isn't reopened")
        XCTAssertTrue(controller.closedAgentChats.isEmpty)
        XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), [sessionID], "the agent is asked at the next launch")
    }

    func testCloseChatOnARowTakesChatsOutOfTheList() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (first, firstID) = try await talkedInChat(controller, window, "First question")
        let panes = controller.agentPaneController
        // A second chat: both are under Chats; "Close Chat" on the row of the one on screen closes it.
        panes.openForNewChat(animated: false)
        let (second, secondID) = try await talkedInChat(controller, window, "Second question")
        XCTAssertNotEqual(firstID, secondID)
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Second question") && self.listed(controller, "First question") }
        XCTAssertEqual(try paneView(controller).titleLabel.stringValue, "Second question", "the header names the chat on screen")
        try press("aere.menu.chat.close", in: controller.sidebarChatMenu(try chatRow(controller, "Second question"), anchor: nil))
        _ = await waitUntil(timeout: 3) { second.phase == .closed }
        XCTAssertEqual(second.phase, .closed)
        XCTAssertTrue(AgentPaneClosedChats.contains(secondID))
        _ = await waitUntil(timeout: 3) { !self.listed(controller, "Second question") }
        XCTAssertFalse(listed(controller, "Second question"))
        XCTAssertTrue(panes.chat === first, "the other chat shows")

        // "Close Chat" on the first chat's row.
        let menu = controller.sidebarChatMenu(try chatRow(controller, "First question"), anchor: nil)
        try press("aere.menu.chat.close", in: menu)
        _ = await waitUntil(timeout: 3) { first.phase == .closed }
        XCTAssertEqual(first.phase, .closed)
        XCTAssertTrue(AgentPaneClosedChats.contains(firstID))
        XCTAssertFalse(listed(controller, "First question"))
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)

        // Only the empty new chat box is left, with nothing to close in the pane (no chat strip, no × of a chat).
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true || panes.chat == nil }
        window.layoutIfNeeded()
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.chatClose", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.chats", in: window))
    }

    func testDeleteChatRemovesItWithUndoThenTheAgentDeletesItsOwnCopy() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        AgentChatRemoval.testAgentDelete = nil
        ProjectDeletion.undoSeconds = 30  // (a slow machine must not run out of Undo here)
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = 8 } }
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (chat, sessionID) = try await talkedInChat(controller, window, "Delete me please")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Delete me please") }
        BrowserWindowController.testChatDeleteAnswer = true

        // Delete, then Undo within the time: it is back (asleep, as a recent chat).
        var menu = controller.sidebarChatMenu(try chatRow(controller, "Delete me please"), anchor: nil)
        XCTAssertEqual(menu.items.map(\.title).filter { !$0.isEmpty }, ["Open Chat", "Close Chat", "Delete Chat…"])
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertEqual(chat.phase, .closed, "the chat stops at once")
        _ = await waitUntil(timeout: 2) { !self.listed(controller, "Delete me please") }
        XCTAssertFalse(listed(controller, "Delete me please"), "the row goes at once")
        let question = BrowserWindowController.lastChatDeleteConfirm?.questionLabel.stringValue ?? ""
        XCTAssertTrue(question.contains("Delete “Delete me please”?"), question)
        XCTAssertTrue(question.contains("deletes it from its own history too"), "the agent said it can delete: \(question)")
        let toast = try XCTUnwrap(BrowserWindowController.projectDeletedToast)
        XCTAssertTrue(toast.message.contains("Deleted “Delete me please”"), toast.message)
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.projectDelete.undo", in: window) as? NSButton)
        undo.performClick(nil)
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty, "nothing left to finish")
        _ = await waitUntil(timeout: 2) { self.listed(controller, "Delete me please") }
        XCTAssertTrue(listed(controller, "Delete me please"), "Undo brings the row back")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty, "an undone delete asks the agent nothing")
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID })

        // Delete for real (a recent row this time): after the Undo time Aere forgets it and the agent deletes it.
        ProjectDeletion.undoSeconds = 0.5
        menu = controller.sidebarChatMenu(try chatRow(controller, "Delete me please"), anchor: nil)
        try press("aere.menu.chat.delete", in: menu)
        _ = await waitUntil(timeout: 2) { !self.listed(controller, "Delete me please") }
        XCTAssertFalse(listed(controller, "Delete me please"))
        _ = await waitUntil(timeout: 5) { rig.launcher.deletedSessions.contains(sessionID) }
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(rig.launcher.deletedSessions, [sessionID], "the agent deleted it from its own history")
        XCTAssertEqual(AgentChatRemoval.lastOutcome, .deleted)
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID }, "gone from Recent too")
        XCTAssertFalse(listed(controller, "Delete me please"))
        let deleter = try XCTUnwrap(rig.launcher.clients.first { $0.deletedSessions.contains(sessionID) })
        _ = await waitUntil(timeout: 3) { deleter.closed }
        XCTAssertTrue(deleter.closed, "the agent started for the delete was ended")
    }

    /// (Managing things) The chat opened as a tab has the same menu on its row in the tab list.
    func testTheChatTabsRowClosesAndDeletesOnRightClick() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        ProjectDeletion.undoSeconds = 30
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = 8 } }
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        paneClick(try paneFind("aere.agentPane.placement", in: window), in: window)
        _ = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.agentChatRow", in: window) != nil }

        // Nothing said yet: there is nothing to delete.
        var menu = try rightClickMenu(on: try paneFind("aere.agentChatRow", in: window))
        XCTAssertEqual(menu.items.map(\.title), ["Open Chat", "", "Close Chat"])
        try await paneSend("Plan my trip", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(panes.chat)

        menu = try rightClickMenu(on: try paneFind("aere.agentChatRow", in: window))
        XCTAssertEqual(menu.items.map(\.title), ["Open Chat", "", "Close Chat", "Delete Chat…"])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .close, .delete]), [])
        try press("aere.menu.chat.close", in: menu)
        XCTAssertNil(driver.findView(identifier: "aere.agentChatRow", in: window), "the row is gone")
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == chat.agentSessionID }, "the chat isn't")

        // Opened again and deleted: gone at once, with Undo.
        XCTAssertTrue(panePressShortcut(in: window))
        _ = await waitUntil(timeout: 5) { controller.isShowingAgentChat && panes.chat?.agentSessionID == chat.agentSessionID }
        let shown = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { shown.phase == .ready }
        BrowserWindowController.testChatDeleteAnswer = true
        menu = try rightClickMenu(on: try paneFind("aere.agentChatRow", in: window))
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertEqual(shown.phase, .closed, "the chat stops at once")
        XCTAssertEqual(AgentChatRemoval.pending.count, 1, "deleted for good after the Undo time")
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.projectDelete.undo", in: window) as? NSButton)
        undo.performClick(nil)
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty)
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == chat.agentSessionID }, "Undo keeps it")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
    }

    func testAnAgentThatCantDeleteKeepsItsCopyAndTheWindowSaysSo() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        rig.launcher.keepsSessionsKinds = [.claude]
        ProjectDeletion.undoSeconds = 0.3
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = 8 } }
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (_, sessionID) = try await talkedInChat(controller, window, "Keep a copy")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Keep a copy") }
        BrowserWindowController.testChatDeleteAnswer = true
        let menu = controller.sidebarChatMenu(try chatRow(controller, "Keep a copy"), anchor: nil)
        try press("aere.menu.chat.delete", in: menu)
        let question = BrowserWindowController.lastChatDeleteConfirm?.questionLabel.stringValue ?? ""
        XCTAssertTrue(question.contains("can't delete chats"), question)
        _ = await waitUntil(timeout: 5) { AgentChatRemoval.lastOutcome != nil }
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(AgentChatRemoval.lastOutcome, .unsupported)
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID }, "Aere forgot it all the same")
        let notice = controller.rootView.pageNotice.message ?? ""
        XCTAssertTrue(notice.contains("keeps its own copy"), notice)
    }

    func testQuittingInsideTheUndoTimeStillDeletesTheChat() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        ProjectDeletion.undoSeconds = 60  // (the quit comes first)
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = 8 } }
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (_, sessionID) = try await talkedInChat(controller, window, "Gone for good")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Gone for good") }
        BrowserWindowController.testChatDeleteAnswer = true
        let menu = controller.sidebarChatMenu(try chatRow(controller, "Gone for good"), anchor: nil)
        try press("aere.menu.chat.delete", in: menu)

        // Aere quits: the chat is forgotten now, and no agent is started on the way out.
        let started = rig.launcher.clients.count
        AgentChatRemoval.finishAllForQuit()
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty)
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID }, "it doesn't come back at the next launch")
        XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), [sessionID])
        XCTAssertEqual(rig.launcher.clients.count, started)

        // The next launch: the agent deletes its copy, once.
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(rig.launcher.deletedSessions, [sessionID])
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty)
    }
}
