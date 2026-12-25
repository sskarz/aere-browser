@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-16, "deleting and closing agent chats") A chat outside projects on the Agents side: ⌘W (and its row's
/// "Close Chat") closes it out of the sidebar's Chats without deleting anything, ⇧⌘T brings it back; "Delete Chat" on
/// its row takes it out with 8 s to undo, then the agent deletes it from its own history (or the toast says it can't). Only
/// while the agent works on it does Aere ask first. A name given to it shows wherever it is listed.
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

    func testEveryChatIsListedHoweverOldAndNoneOfAProject() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = [AgentChatSessionSummary(id: "old-119", title: "Chat 119", cwd: nil, updatedAt: nil)]
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let count = 120
        for index in 0..<count {
            var chat = AgentPaneLastChat(kind: .claude, sessionID: "old-\(index)", cwd: nil, title: "Chat \(index)")
            chat.profileID = controller.currentSpace.profileID
            chat.savedAt = Date(timeIntervalSinceNow: -Double(index + 1) * 86_400)
            if index == 3 { chat.spaceID = UUID() }
            AgentPaneRecentChats.record(chat)
        }
        ProjectSpaces.changed()
        let section = controller.rootView.sidebar.projectSection
        _ = await waitUntil(timeout: 3) { section.model?.chats.filter { $0.title.hasPrefix("Chat ") }.count == count - 1 }
        window.layoutIfNeeded()
        let titles = section.model?.chats.map(\.title).filter { $0.hasPrefix("Chat ") }
        XCTAssertEqual(titles, (0..<count).filter { $0 != 3 }.map { "Chat \($0)" }, "all of them, the one used last first; no thread")
        XCTAssertLessThan(section.chatRows.count, count / 2, "only those in view have a row")
        XCTAssertNil(section.chatRows.first { $0.title == "Chat 119" })

        // Scrolled to the end (the list's own scrolling), the oldest is there and opens.
        let scroll = try XCTUnwrap(section.enclosingScrollView)
        let document = try XCTUnwrap(scroll.documentView)
        document.scroll(NSPoint(x: 0, y: document.bounds.height))
        window.layoutIfNeeded()
        let row = try XCTUnwrap(section.chatRows.first { $0.title == "Chat 119" })
        XCTAssertFalse(row.visibleRect.isEmpty)
        let used = AgentPaneRecentChats.load().first { $0.sessionID == "old-119" }?.savedAt
        paneClick(row, in: window)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.chat?.agentSessionID == "old-119" && panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.agentSessionID, "old-119")
        XCTAssertEqual(section.model?.chats.last?.title, "Chat 119", "reading it doesn't move it")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "old-119" }?.savedAt, used)

        // Written in, it is the one used last.
        try await paneSend("Still there?", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 3) { section.model?.chats.first?.title == "Chat 119" }
        XCTAssertEqual(section.model?.chats.first?.title, "Chat 119")
        XCTAssertEqual(AgentPaneRecentChats.load().first?.sessionID, "old-119")
    }

    func testTheChatListKeepsItsPlaceWhileTabsAreInFront() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        plainAgentsSide(controller)
        for index in 0..<80 {
            var chat = AgentPaneLastChat(kind: .claude, sessionID: "old-\(index)", cwd: nil, title: "Chat \(index)")
            chat.profileID = controller.currentSpace.profileID
            chat.savedAt = Date(timeIntervalSinceNow: -Double(index + 1) * 86_400)
            AgentPaneRecentChats.record(chat)
        }
        ProjectSpaces.changed()
        let sidebar = controller.rootView.sidebar, section = sidebar.projectSection
        _ = await waitUntil(timeout: 3) { section.model?.chats.filter { $0.title.hasPrefix("Chat ") }.count == 80 }
        window.layoutIfNeeded()
        let clip = sidebar.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 900))
        sidebar.scrollView.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minY, 900, accuracy: 1)

        controller.setProjectSide(.tabs)
        window.layoutIfNeeded()
        XCTAssertLessThan(clip.bounds.minY, 900, "the tabs don't start where the chats were")
        controller.setProjectSide(.agents)
        window.layoutIfNeeded()
        XCTAssertEqual(clip.bounds.minY, 900, accuracy: 1)
        XCTAssertTrue(section.chatRows.contains { !$0.visibleRect.isEmpty }, "with its rows there")

        // A tab selected behind the list doesn't pull it to that tab's hidden row.
        var content = sidebar.content
        content.selectedID = try XCTUnwrap(sidebar.rows.first).tab.id
        sidebar.apply(content)
        XCTAssertEqual(clip.bounds.minY, 900, accuracy: 1)

        // Another Space's chats start at the top.
        content.currentSpaceID = UUID()
        sidebar.apply(content)
        XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
        controller.reloadSidebar()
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
        BrowserWindowController.testChatDeleteAnswer = false

        // Delete (nothing is lost, so nothing is asked), then Undo within the time: it is back as it was, its agent with it.
        var menu = controller.sidebarChatMenu(try chatRow(controller, "Delete me please"), anchor: nil)
        XCTAssertEqual(menu.items.map(\.title).filter { !$0.isEmpty }, ["Open Chat", "Rename Chat…", "Close Chat", "Delete Chat"])
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertNil(ProjectSpaces.controller(of: chat), "the chat leaves the window at once")
        _ = await waitUntil(timeout: 2) { !self.listed(controller, "Delete me please") }
        XCTAssertFalse(listed(controller, "Delete me please"), "the row goes at once")
        XCTAssertNil(BrowserWindowController.lastChatDeleteConfirm)
        let toast = try XCTUnwrap(BrowserWindowController.projectDeletedToast)
        XCTAssertEqual(toast.message, "Deleted “Delete me please”", "its agent deletes its copy too")
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.projectDelete.undo", in: window) as? NSButton)
        undo.performClick(nil)
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty, "nothing left to finish")
        _ = await waitUntil(timeout: 2) { self.listed(controller, "Delete me please") }
        XCTAssertTrue(listed(controller, "Delete me please"), "Undo brings the row back")
        XCTAssertNotNil(ProjectSpaces.controller(of: chat))
        XCTAssertEqual(chat.phase, .ready, "its agent never stopped")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty, "an undone delete asks the agent nothing")
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID })

        // While the agent works on it, its row's menu asks first; Cancel leaves it at work.
        XCTAssertTrue(chat.deliver("[slow] keep at it", from: nil))
        _ = await waitUntil(timeout: 3) { chat.isAtWork }
        menu = controller.sidebarChatMenu(try chatRow(controller, "Delete me please"), anchor: nil)
        XCTAssertEqual(menu.items.last?.title, "Delete Chat…")
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertEqual(BrowserWindowController.lastChatDeleteConfirm?.questionLabel.stringValue,
                       "Delete “Delete me please”? Claude Code is working on it. Undo brings the chat back, but not this work.")
        XCTAssertTrue(chat.isAtWork && AgentChatRemoval.pending.isEmpty)
        chat.cancel()
        _ = await waitUntil(timeout: 3) { !chat.isAtWork }

        // Delete for real: after the Undo time Aere forgets it and the agent deletes it.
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
        XCTAssertEqual(menu.items.map(\.title), ["Open Chat", "Rename Chat…", "", "Close Chat", "Delete Chat"])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .rename, .close, .delete]), [])
        try press("aere.menu.chat.close", in: menu)
        XCTAssertNil(driver.findView(identifier: "aere.agentChatRow", in: window), "the row is gone")
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == chat.agentSessionID }, "the chat isn't")

        // Opened again and deleted: gone at once, with Undo.
        XCTAssertTrue(panePressShortcut(in: window))
        _ = await waitUntil(timeout: 5) { controller.isShowingAgentChat && panes.chat?.agentSessionID == chat.agentSessionID }
        let shown = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { shown.phase == .ready }
        menu = try rightClickMenu(on: try paneFind("aere.agentChatRow", in: window))
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertNil(ProjectSpaces.controller(of: shown), "the chat leaves the window at once")
        XCTAssertEqual(AgentChatRemoval.pending.count, 1, "deleted for good after the Undo time")
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.projectDelete.undo", in: window) as? NSButton)
        undo.performClick(nil)
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty)
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == chat.agentSessionID }, "Undo keeps it")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
    }

    func testAnAgentThatCantDeleteKeepsItsCopyAndTheToastSaysSo() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        rig.launcher.keepsSessionsKinds = [.claude]
        ProjectDeletion.undoSeconds = 60
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = 8 } }
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (_, sessionID) = try await talkedInChat(controller, window, "Keep a copy")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Keep a copy") }
        let menu = controller.sidebarChatMenu(try chatRow(controller, "Keep a copy"), anchor: nil)
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertEqual(BrowserWindowController.projectDeletedToast?.message, "Deleted “Keep a copy”. Claude Code keeps its own copy.")
        // The new chat that takes its place starts an agent of its own. After that nothing does.
        let panes = controller.agentPaneController
        let isReady = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        XCTAssertTrue(isReady, "a new chat shows")
        let started = rig.launcher.clients.count
        AgentChatRemoval.finish(try XCTUnwrap(AgentChatRemoval.pending.keys.first), askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(rig.launcher.clients.count, started, "it said it can't: it isn't started for nothing")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == sessionID }, "Aere forgot it all the same")
        XCTAssertFalse(listed(controller, "Keep a copy"))

        // The agent still lists it: Aere never does again, not in the History and not after a relaunch.
        XCTAssertTrue(ProjectDeletion.isHidden(session: sessionID, kind: .claude))
        XCTAssertTrue(AgentDeletedChats.contains(sessionID, kind: .claude), "kept in the settings")
        XCTAssertFalse(controller.reopenClosedAgentChat())
    }

    /// (Managing things) The name the person gives a plain chat shows wherever it is listed, also once it is closed.
    func testRenamingAPlainChatShowsEverywhere() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (chat, sessionID) = try await talkedInChat(controller, window, "Plan my trip")
        addTeardownBlock { MainActor.assumeIsolated { AgentChatNames.clear() } }
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Plan my trip") }
        chat.rename("Japan 2027")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Japan 2027") }
        XCTAssertTrue(listed(controller, "Japan 2027"), "in the sidebar")
        XCTAssertEqual(try paneView(controller).titleLabel.stringValue, "Japan 2027", "in the header")
        XCTAssertEqual(AgentChatNames.name(of: sessionID, kind: .claude), "Japan 2027", "saved for the next launch")
        try press("aere.menu.chat.close", in: controller.sidebarChatMenu(try chatRow(controller, "Japan 2027"), anchor: nil))
        controller.agentPaneController.openForNewChat(animated: false)
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 5) { pane.recentList.rows.contains { $0.item.title == "Japan 2027" } }
        let row = try XCTUnwrap(pane.recentList.rows.first { $0.item.title == "Japan 2027" }, "in Recent")
        let menu = try rightClickMenu(on: row)
        XCTAssertEqual(menu.items.map(\.title).filter { !$0.isEmpty }, ["Open Chat", "Rename Chat…", "Delete Chat"])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .rename, .delete]), [])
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

    // MARK: Deleted while something goes on

    private func useLongUndo() {
        ProjectDeletion.undoSeconds = 60
        AgentChatRemoval.testAgentDelete = nil
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = 8 } }
    }

    /// Confirmed while the agent works: the turn stops, what waited behind it never goes, and Undo brings the chat back.
    func testDeletingAWorkingChatStopsItAndSendsNothingMore() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (chat, _) = try await talkedInChat(controller, window, "Busy chat")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Busy chat") }
        let client = try XCTUnwrap(rig.launcher.clients.last { $0.isAlive })
        XCTAssertTrue(chat.deliver("[slow] keep at it", from: nil))
        _ = await waitUntil(timeout: 3) { chat.phase == .running && client.prompts.count == 2 }
        XCTAssertTrue(chat.deliver("And then this", from: "Codex"))
        let prompts = client.prompts.count
        BrowserWindowController.testChatDeleteAnswer = true
        try press("aere.menu.chat.delete", in: controller.sidebarChatMenu(try chatRow(controller, "Busy chat"), anchor: nil))
        XCTAssertNotNil(BrowserWindowController.lastChatDeleteConfirm, "it asked first")
        XCTAssertNil(ProjectSpaces.controller(of: chat))
        _ = await waitUntil(timeout: 4) { chat.phase == .ready }
        XCTAssertEqual(chat.phase, .ready, "the turn stopped")
        XCTAssertEqual(client.cancels, 1)
        _ = await waitUntil(timeout: 0.5) { client.prompts.count > prompts }
        XCTAssertEqual(client.prompts.count, prompts, "nothing is sent from a deleted chat")

        let undo = try XCTUnwrap(driver.findView(identifier: "aere.projectDelete.undo", in: window) as? NSButton)
        undo.performClick(nil)
        XCTAssertNotNil(ProjectSpaces.controller(of: chat))
        _ = await waitUntil(timeout: 0.5) { client.prompts.count > prompts }
        XCTAssertEqual(client.prompts.count, prompts, "nor by Undo")
        XCTAssertFalse(chat.hasMessageWaiting)
        guard case .notice(let text, _)? = chat.entries.last?.kind else { return XCTFail("it says what wasn't sent") }
        XCTAssertTrue(text.hasPrefix("This message wasn't sent"), text)
    }

    /// Deleted while its agent starts: the first message never goes, and the session id that comes late is forgotten too.
    func testAChatDeletedWhileItStartsSendsNothingAndIsForgotten() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let (controller, _) = try paneWindow()
        plainAgentsSide(controller)
        let panes = controller.agentPaneController

        func startAndDelete() async throws -> (AgentPaneChat, FakePaneChatClient, UUID) {
            _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }  // (the empty box makes room)
            rig.launcher.holdsStart = true
            let before = rig.launcher.clients.count
            let chat = try XCTUnwrap(panes.startChat(rig.launcher.choiceList[0], workplace: AgentChatWorkplace.none,
                                                     firstMessage: ("Carry on from here", "Codex")))
            _ = await waitUntil(timeout: 5) { rig.launcher.clients.count > before }
            rig.launcher.holdsStart = false
            let client = try XCTUnwrap(rig.launcher.clients.last)
            XCTAssertEqual(chat.phase, .starting)
            XCTAssertEqual(AgentChatRemoval.work(kind: .claude, sessionID: nil, open: chat), .turn, "a message is on its way: it asks")
            let key = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: nil, title: "New", profileID: nil, open: chat, in: controller))
            client.releaseStart()
            _ = await waitUntil(timeout: 5) { chat.phase == .ready }
            XCTAssertEqual(chat.phase, .ready)
            _ = await waitUntil(timeout: 0.5) { !client.prompts.isEmpty }
            XCTAssertTrue(client.prompts.isEmpty)
            return (chat, client, key)
        }

        let (chat, client, key) = try await startAndDelete()
        XCTAssertTrue(AgentChatRemoval.undo(key))
        _ = await waitUntil(timeout: 0.5) { !client.prompts.isEmpty }
        XCTAssertTrue(client.prompts.isEmpty, "Undo brings the message back unsent")
        XCTAssertTrue(chat.entries.contains { if case .user(let text, _) = $0.kind { text == "Carry on from here" } else { false } })

        let (other, _, last) = try await startAndDelete()
        let id = try XCTUnwrap(other.agentSessionID)
        XCTAssertTrue(AgentChatRemoval.isGone(id, kind: .claude), "the late id counts as deleted at once")
        AgentChatRemoval.finish(last, askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == id })
        XCTAssertTrue(AgentDeletedChats.contains(id, kind: .claude))
        // (The empty new chats these replaced are forgotten by the agent as well.)
        XCTAssertEqual(rig.launcher.deletedSessions.filter { $0 == id }, [id], "asked for once")
        XCTAssertFalse(rig.launcher.deletedSessions.contains(try XCTUnwrap(chat.agentSessionID)), "the one Undo brought back stays")
    }

    /// A command left running ends with the chat, so deleting it asks.
    func testDeletingAChatWithSomethingInTheBackgroundAsks() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (chat, _) = try await talkedInChat(controller, window, "Server chat")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Server chat") }
        try XCTUnwrap(rig.launcher.clients.last { $0.isAlive }).emitForTests(.background(tasks: 1, inTurn: false))
        _ = await waitUntil(timeout: 3) { chat.backgroundTasks == 1 }
        BrowserWindowController.testChatDeleteAnswer = false
        let menu = controller.sidebarChatMenu(try chatRow(controller, "Server chat"), anchor: nil)
        XCTAssertEqual(menu.items.last?.title, "Delete Chat…")
        try press("aere.menu.chat.delete", in: menu)
        XCTAssertEqual(BrowserWindowController.lastChatDeleteConfirm?.questionLabel.stringValue,
                       "Delete “Server chat”? Claude Code still runs something in the background for it. That stops when the chat is deleted.")
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty)
    }

    /// (Review) Asked about something in the background; by the time of the answer it works on a message: asked again, once.
    func testAnAnswerThatWouldLoseMoreThanWasSaidAsksAgain() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (chat, _) = try await talkedInChat(controller, window, "Busier chat")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Busier chat") }
        try XCTUnwrap(rig.launcher.clients.last { $0.isAlive }).emitForTests(.background(tasks: 1, inTurn: false))
        _ = await waitUntil(timeout: 3) { chat.backgroundTasks == 1 }
        BrowserWindowController.testChatDeleteAnswer = nil
        try press("aere.menu.chat.delete", in: controller.sidebarChatMenu(try chatRow(controller, "Busier chat"), anchor: nil))
        let first = try XCTUnwrap(BrowserWindowController.lastChatDeleteConfirm)
        XCTAssertTrue(chat.deliver("[slow] keep at it", from: nil))
        _ = await waitUntil(timeout: 3) { chat.hasTurnAtStake }
        first.onDelete?()
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty, "the answer was to another question")
        let second = try XCTUnwrap(BrowserWindowController.lastChatDeleteConfirm)
        XCTAssertFalse(first === second)
        XCTAssertTrue(second.questionLabel.stringValue.contains("is working on it"), second.questionLabel.stringValue)
        second.onDelete?()
        XCTAssertEqual(AgentChatRemoval.pending.count, 1)
        XCTAssertNil(ProjectSpaces.controller(of: chat))
    }

    /// (Review) Two chats in one copy (Switch agent): one is deleted, the other closes while Undo shows. The copy stays, and Undo
    /// brings the chat back into it; once both are gone, so is the copy.
    func testACopySharedWithADeletedChatStaysForItsUndo() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let project = try makeGitProject("shared")
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        let (controller, _) = try paneWindow()
        plainAgentsSide(controller)
        let panes = controller.agentPaneController
        let place = try await AgentWorktrees.makeCopy(of: project, agent: "Claude Code")
        let copy = try XCTUnwrap(place.copy)
        let closed = try XCTUnwrap(panes.startChat(rig.launcher.choiceList[0], workplace: place))
        _ = await waitUntil(timeout: 5) { closed.phase == .ready }
        let deleted = try XCTUnwrap(panes.startChat(rig.launcher.choiceList[0], workplace: place))
        _ = await waitUntil(timeout: 5) { deleted.phase == .ready }
        let key = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: deleted.agentSessionID, title: "", profileID: nil, open: deleted,
                                                       in: controller))
        panes.closeChat(closed, ask: true)
        XCTAssertTrue(panes.keptCopies.contains(copy), "the deleted chat may come back to it")
        XCTAssertTrue(AgentChatRemoval.undo(key))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(panes.chats.contains { $0 === deleted })
        panes.closeChat(deleted, ask: true)
        let gone = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
        XCTAssertTrue(gone, "nobody needs it any more")
    }

    /// Agents switched off during the Undo: the delete is final, but no agent starts until they are on again.
    func testAgentsSwitchedOffDuringTheUndoStartNoAgent() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let (controller, window) = try paneWindow()
        plainAgentsSide(controller)
        let (_, sessionID) = try await talkedInChat(controller, window, "Switched off")
        _ = await waitUntil(timeout: 3) { self.listed(controller, "Switched off") }
        try press("aere.menu.chat.delete", in: controller.sidebarChatMenu(try chatRow(controller, "Switched off"), anchor: nil))
        XCTAssertEqual(AgentChatRemoval.pending.count, 1)
        let clients = rig.launcher.clients.count
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertTrue(AgentChatRemoval.pending.isEmpty, "its window's chats ended")
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(rig.launcher.clients.count, clients, "no agent starts while they are off")
        XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), [sessionID])
        AereSettings.shared.setAgentsEnabled(true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(rig.launcher.deletedSessions, [sessionID])
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty)
    }

    // MARK: Opened again right after a launch (2026-12-24)

    /// A saved chat, as after a relaunch: the pane was never opened, and Aere still looks for the agents. The Tabs side shows.
    private func savedChatAfterARelaunch(_ rig: PaneRig, _ controller: BrowserWindowController, _ window: NSWindow,
                                         _ text: String) async throws -> (ProjectSectionModel.ChatRow, String) {
        rig.launcher.historyByKind[.claude] = []
        plainAgentsSide(controller)
        let (_, sessionID) = try await talkedInChat(controller, window, text)
        // Its agent sends the conversation when it is opened again: a chat with nothing in it shows the new chat box.
        rig.launcher.replay[sessionID] = [(user: text, agent: "Here is a plan.")]
        let panes = controller.agentPaneController
        panes.close(animated: false)
        panes.forgetChoicesForTests()
        controller.setProjectSide(.tabs)
        rig.launcher.holdsChoices = true
        let saved = try XCTUnwrap(AgentPaneRecentChats.load().first { $0.sessionID == sessionID })
        return (.init(id: .recent(saved), kind: .claude, title: text, at: Date(), needsYou: false, isSelected: false), sessionID)
    }

    /// An older chat clicked before the agents are known opened an empty new chat: the click was dropped.
    func testAnOlderChatClickedRightAfterALaunchOpensOnceTheAgentsAreKnown() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let (row, sessionID) = try await savedChatAfterARelaunch(rig, controller, window, "Plan my trip")
        let panes = controller.agentPaneController
        let starts = panes.autoStarts
        controller.openSidebarChat(row)
        window.layoutIfNeeded()
        let pane = try paneView(controller)
        XCTAssertNil(panes.chat)
        XCTAssertEqual(panes.chatOnItsWay?.sessionID, sessionID)
        XCTAssertEqual(pane.titleLabel.stringValue, "Plan my trip", "its page is up at once")
        XCTAssertTrue(pane.empty.isHidden, "not the new chat box")
        XCTAssertTrue(pane.recentList.isHidden)
        XCTAssertFalse(pane.composerCard.isHidden, "the message box is where it stays")
        XCTAssertTrue(window.firstResponder === pane.composer, "typing goes to it at once")
        XCTAssertTrue(try chatRow(controller, "Plan my trip").isSelected, "its row is lit")
        let box = pane.composerCard.frame
        pane.composer.insertText("and the hotel", replacementRange: NSRange(location: 0, length: 0))

        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready }
        window.layoutIfNeeded()
        XCTAssertEqual(panes.chat?.agentSessionID, sessionID)
        XCTAssertNil(panes.chatOnItsWay)
        XCTAssertEqual(panes.autoStarts, starts, "no new chat started in its place")
        XCTAssertEqual(pane.composer.string, "and the hotel", "what was typed for it meanwhile goes with it")
        XCTAssertEqual(pane.composerCard.frame.minX, box.minX, accuracy: 0.5)
        XCTAssertEqual(pane.composerCard.frame.maxY, box.maxY, accuracy: 0.5)
        XCTAssertTrue(window.firstResponder === pane.composer, "and typing goes on in it")
    }

    /// The person went on typing somewhere else before the agents were known: the chat opens, the keyboard stays there.
    func testAChatOnItsWayLeavesTheKeyboardWhereItWentMeanwhile() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let (row, sessionID) = try await savedChatAfterARelaunch(rig, controller, window, "Plan my trip")
        let panes = controller.agentPaneController
        controller.openSidebarChat(row)
        XCTAssertNotNil(panes.chatOnItsWay)
        let elsewhere = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        try XCTUnwrap(window.contentView).addSubview(elsewhere)
        defer { elsewhere.removeFromSuperview() }
        XCTAssertTrue(window.makeFirstResponder(elsewhere))
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.agentSessionID, sessionID)
        XCTAssertTrue(window.firstResponder === elsewhere)
    }

    /// Something else picked meanwhile goes first, and an agent that turns out not to be set up is said, not dropped.
    func testAnOlderChatOnItsWayGivesWayToANewOneAndSaysWhenItsAgentIsGone() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let (row, sessionID) = try await savedChatAfterARelaunch(rig, controller, window, "Plan my trip")
        let panes = controller.agentPaneController
        controller.openSidebarChat(row)
        panes.forgetChatOnItsWay("another")
        XCTAssertNotNil(panes.chatOnItsWay)
        controller.newPlainChat()
        XCTAssertNil(panes.chatOnItsWay)
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.isNewChat, true, "the new chat that was asked for")
        XCTAssertNotEqual(panes.chat?.agentSessionID, sessionID)

        // Its agent isn't on this Mac any more.
        panes.close(animated: false)
        panes.forgetChoicesForTests()
        rig.launcher.holdsChoices = true
        rig.launcher.choiceList.removeAll { $0.kind == .claude }
        controller.openSidebarChat(row)
        XCTAssertNotNil(panes.chatOnItsWay)
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 5) { panes.chatOnItsWay == nil }
        XCTAssertNil(panes.chatOnItsWay)
        let said = controller.rootView.pageNotice.message ?? ""
        XCTAssertTrue(said.contains("isn't set up on this Mac"), said)

        // Closed while it waits: it doesn't open after all.
        panes.close(animated: false)
        panes.forgetChoicesForTests()
        rig.launcher.holdsChoices = true
        controller.openSidebarChat(row)
        XCTAssertNotNil(panes.chatOnItsWay)
        controller.closeSidebarChat(row)
        XCTAssertNil(panes.chatOnItsWay)
    }

    /// Left again before the agents are known: what was typed for it is there when it is opened later.
    func testWordsForAChatOnItsWayWaitWhenItIsLeft() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let (row, sessionID) = try await savedChatAfterARelaunch(rig, controller, window, "Plan my trip")
        let panes = controller.agentPaneController
        controller.openSidebarChat(row)
        XCTAssertNotNil(panes.chatOnItsWay)
        try paneView(controller).composer.insertText("and the hotel", replacementRange: NSRange(location: 0, length: 0))
        controller.newPlainChat()
        XCTAssertNil(panes.chatOnItsWay)
        XCTAssertEqual(try paneView(controller).composer.string, "", "they aren't the new chat's")
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready }
        controller.openSidebarChat(row)
        XCTAssertNil(panes.chat?.agentSessionID, "it only starts")
        let listed = ProjectSpaces.sectionModel(for: controller.currentSpace, in: controller)?.chats.filter { $0.title == "Plan my trip" }
        XCTAssertEqual(listed?.count, 1, "its row is there once, also while it starts")
        _ = await waitUntil(timeout: 8) { panes.chat?.agentSessionID == sessionID && panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.agentSessionID, sessionID)
        XCTAssertEqual(try paneView(controller).composer.string, "and the hotel")
    }

    /// The launch sweep leaves the folders of a deleted chat alone while its Undo shows.
    func testASetAsideChatStillUsesItsFolder() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        useLongUndo()
        let (controller, _) = try paneWindow()
        plainAgentsSide(controller)
        let folder = try makePlainFolder("set-aside")
        let chat = try XCTUnwrap(controller.agentPaneController.startChat(rig.launcher.choiceList[0], workplace: .sameFolder(folder)))
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        let key = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: chat.agentSessionID, title: "", profileID: nil, open: chat,
                                                       in: controller))
        XCTAssertTrue(AgentPaneFeature.foldersInUse().contains(folder.standardizedFileURL.path))
        AgentChatRemoval.finish(key, askAgent: false)
        XCTAssertFalse(AgentPaneFeature.foldersInUse().contains(folder.standardizedFileURL.path))
    }
}
