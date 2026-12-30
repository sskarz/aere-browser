@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project Spaces, step 1, 2026-12-13) Several agent chats in one window, each working in a real folder: switching
/// (2026-12-16: no chat strip; the header names the chat, Recent and the sidebar switch), closing, "Work in" (a folder picked in plain language, its own copy as a git
/// worktree, no folder), the run limit and its line, resting idle chats and waking them, and the pane's × keeping chats
/// that were talked in.
extension AgentPaneE2ETests {
    // MARK: Several chats

    func testSeveralChatsWorkSideBySideInOneWindow() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let first = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("hello A", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        // (2026-12-16) No chat strip: the header names the chat on screen (its first message, as in the sidebar).
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.chats", in: window), "no chat strip")
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.chatClose", in: window))
        XCTAssertEqual(pane.titleLabel.stringValue, "hello A", "a chat is named by its first message")

        // New Chat: the first chat goes on; the new chat box's Recent lists it.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) { panes.chat?.isNewChat == true && panes.chats.count == 2 }
        XCTAssertTrue(first.isAlive, "the first chat keeps running")
        XCTAssertEqual(panes.chats.count, 2)
        _ = await waitUntil(timeout: 3) { pane.recentList.rows.first?.item.title == "hello A" }
        XCTAssertEqual(pane.recentList.rows.first?.item.title, "hello A", "Recent lists the open chat")

        // A second chat.
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready && panes.chats.count == 2 }
        let second = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertFalse(second === first)
        try await paneSend("hello B", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(paneTranscriptText(controller).contains("You said: hello B"))
        XCTAssertFalse(paneTranscriptText(controller).contains("hello A"), "each chat has its own transcript")
        XCTAssertEqual(pane.titleLabel.stringValue, "hello B", "the header follows the chat on screen")

        // Switching: New Chat, then the chat's Recent row (real clicks); the empty box it leaves ends.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) { panes.chat?.isNewChat == true && pane.recentList.rows.contains { $0.item.title == "hello A" } }
        let rowA = try XCTUnwrap(pane.recentList.rows.first { $0.item.title == "hello A" })
        paneClick(rowA, in: window)
        _ = await waitUntil(timeout: 2) { panes.chat === panes.chats.first && panes.chats.count == 2 }
        XCTAssertTrue(paneTranscriptText(controller).contains("You said: hello A"))
        XCTAssertEqual(pane.titleLabel.stringValue, "hello A")
        XCTAssertEqual(panes.chats.count, 2, "the empty box went")

        // A chat that isn't on screen keeps working: Recent says so.
        paneShowChat(controller, panes.chats[1])
        try await paneSend("[slow] keep going", controller: controller, window: window)
        _ = await waitUntil(timeout: 2) { panes.chat?.isRunning == true }
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) { pane.recentList.rows.contains { $0.item.title == "hello B" } }
        let busyRow = try XCTUnwrap(pane.recentList.rows.first { $0.item.title == "hello B" })
        XCTAssertTrue(busyRow.item.state.hasPrefix("Working"), busyRow.item.state)
        XCTAssertEqual(panes.status(of: panes.chats[1]).word, "working")
        paneClick(try XCTUnwrap(pane.recentList.rows.first { $0.item.title == "hello A" }), in: window)
        _ = await waitUntil(timeout: 2) { panes.chat === panes.chats.first && panes.chats.count == 2 }
        XCTAssertEqual(panes.chats.count, 2)
        await paneSnapshot(window, "agent-pane-several-chats-light")
        await paneSnapshot(window, "agent-pane-several-chats-dark")
        panes.chats[1].cancel()
        _ = await waitUntil(timeout: 3) { panes.chats[1].phase == .ready }

        // Closing the chat on screen ends only that chat; the other shows.
        paneCloseChat(controller)
        _ = await waitUntil(timeout: 3) { first.closed }
        XCTAssertTrue(first.closed)
        XCTAssertTrue(second.isAlive)
        XCTAssertEqual(panes.chats.count, 1)
        XCTAssertTrue(panes.chat === panes.chats.first)
        XCTAssertEqual(pane.titleLabel.stringValue, "hello B")
    }

    func testThePanesCloseKeepsChatsThatWereTalkedIn() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let talked = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("keep me", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chats.count == 2 && panes.chat?.phase == .ready }
        let empty = try XCTUnwrap(rig.launcher.clients.last)

        // The pane's ×: the empty chat ends, the one with messages stays (its process too).
        paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
        _ = await waitUntil(timeout: 3) { empty.closed }
        XCTAssertFalse(controller.isAgentPaneOpen)
        XCTAssertTrue(empty.closed)
        XCTAssertTrue(talked.isAlive)
        XCTAssertEqual(panes.chats.count, 1)

        // ⇧⌘A brings it back as it was.
        XCTAssertTrue(panePressShortcut(in: window))
        let back = try paneView(controller)
        XCTAssertEqual(back.mode, .chat)
        XCTAssertTrue(paneTranscriptText(controller).contains("You said: keep me"))
        XCTAssertEqual(rig.launcher.clients.count, 2, "nothing restarted")

        // Closing the window's pane for good (window close, Agents off) ends every chat.
        panes.close(animated: false)
        _ = await waitUntil(timeout: 3) { talked.closed }
        XCTAssertTrue(talked.closed)
        XCTAssertTrue(panes.chats.isEmpty)
    }

    // MARK: Memory

    func testMessagesWaitOnlyWhileMemoryIsTight() async throws {
        let rig = paneRig()
        let slots = AgentRunSlots.shared
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("[slow] busy", controller: controller, window: window)
        _ = await waitUntil(timeout: 2) { panes.chat?.isRunning == true }
        let busy = try XCTUnwrap(panes.chat)
        XCTAssertEqual(slots.running.count, 1)

        // Memory is tight: a second chat's message waits for the one that works.
        slots.setPressure(true)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chats.count == 2 && panes.chat?.phase == .ready }
        let waiter = try XCTUnwrap(rig.launcher.clients.last)
        try await paneSend("after you", controller: controller, window: window)
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.phase, .waiting)
        XCTAssertTrue(waiter.prompts.isEmpty, "nothing went to the agent yet")
        XCTAssertEqual(pane.status, "waiting for memory")
        XCTAssertEqual(paneWorkingPhrase(pane), "waiting for memory to free up")
        window.layoutIfNeeded()
        XCTAssertFalse(pane.stopButton.isHidden, "Stop takes a waiting message back")
        XCTAssertEqual(AgentPaneChatStatus.of(chat, needsYou: false).line, "Waiting for memory to free up")
        await paneSnapshot(window, "agent-pane-waiting-for-memory-light")

        // The busy chat stops: the waiting message starts on its own, tight or not (2026-12-19: on a Mac resting in "warning"
        // even the only chat used to wait for good).
        busy.cancel()
        let ran = await waitUntil(timeout: 5) { waiter.prompts.count == 1 }
        XCTAssertTrue(ran, "the waiting message started when nothing else worked")
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(paneTranscriptText(controller).contains("You said: after you"))
        XCTAssertTrue(slots.running.isEmpty && slots.waiting.isEmpty)

        // Stop on a waiting message: it leaves the line and never reaches the agent.
        try await paneSend("[slow] keep working", controller: controller, window: window)
        _ = await waitUntil(timeout: 2) { chat.isRunning }
        paneShowChat(controller, busy)
        _ = await waitUntil(timeout: 2) { panes.chat === busy }
        try await paneSend("never mind", controller: controller, window: window)
        XCTAssertEqual(busy.phase, .waiting)
        paneClick(pane.stopButton, in: window)
        _ = await waitUntil(timeout: 2) { busy.phase == .ready }
        XCTAssertTrue(paneTranscriptText(controller).contains("Stopped before it started."))
        XCTAssertEqual(slots.waiting.count, 0)

        // One more waits, and starts beside the working one when memory eases.
        try await paneSend("when there's room", controller: controller, window: window)
        XCTAssertEqual(busy.phase, .waiting)
        slots.setPressure(false)
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(paneTranscriptText(controller).contains("You said: when there's room"))
        XCTAssertTrue(chat.isRunning)
        chat.cancel()
        _ = await waitUntil(timeout: 3) { chat.phase == .ready }
    }

    // MARK: Resting

    func testAnIdleChatRestsAndPicksUpWhereItLeftOff() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []  // it reopens its sessions
        AgentPaneChat.restAfter = 0.3
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let first = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(panes.chat)

        // Before its first message the agent has nothing on disk to reopen: it never rests.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertEqual(chat.restCount, 0)

        try await paneSend("remember me", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let sessionID = try XCTUnwrap(chat.openSessionID)
        let agentSession = try XCTUnwrap(chat.agentSessionID)
        let rested = await waitUntil(timeout: 3) { chat.phase == .resting }
        XCTAssertTrue(rested, "idle past restAfter, it rests")
        let closed = await waitUntil(timeout: 3) { first.closed }
        XCTAssertTrue(closed, "its program closed")
        XCTAssertTrue(rig.keys.revoked.contains(sessionID), "its MCP key went with it")
        XCTAssertNotNil(AgentSessionManager.shared.sessions[sessionID], "its browser session (and tabs) stay")
        let pane = try paneView(controller)
        XCTAssertEqual(pane.status, "resting")
        XCTAssertTrue(pane.sendButton.isEnabled, "a resting chat takes a message")
        await paneSnapshot(window, "agent-pane-resting-light")

        // A message wakes it: a new program reopens the same session, the transcript isn't replayed twice.
        rig.launcher.replay[agentSession] = [(user: "remember me", agent: "You said: remember me.")]
        try await paneSend("again", controller: controller, window: window)
        let woke = await waitUntil(timeout: 5) { rig.launcher.clients.count == 2 && rig.launcher.clients[1].loaded == [agentSession] }
        XCTAssertTrue(woke)
        _ = await waitUntil(timeout: 5) { chat.phase == .ready && rig.launcher.clients[1].prompts.count == 1 }
        let text = paneTranscriptText(controller)
        XCTAssertEqual(text.components(separatedBy: "U: remember me").count - 1, 1, text)
        XCTAssertTrue(text.contains("You said: again"), text)
        XCTAssertEqual(chat.wakeCount, 1)
        XCTAssertNotNil(rig.keys.issued[sessionID], "a fresh key for the same session")

        // (2026-12-16) Picking a resting chat in Recent only shows it: no agent starts to be looked at (it said
        // "working" for a moment, then idle again). A message wakes it.
        let rested2 = await waitUntil(timeout: 3) { chat.phase == .resting }
        XCTAssertTrue(rested2)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) { panes.chat?.isNewChat == true && !(self.paneRecentRows(controller).isEmpty) }
        XCTAssertEqual(panes.status(of: chat).word, "resting")
        XCTAssertTrue(paneRecentRows(controller).first?.item.state.hasPrefix("Resting") == true)
        let programs = rig.launcher.clients.count
        paneClick(try paneFind("aere.agentPane.recent.0", in: window), in: window)
        _ = await waitUntil(timeout: 3) { panes.chat === chat }
        XCTAssertTrue(panes.chat === chat)
        let woke2 = await waitUntil(timeout: 1) { chat.phase != .resting }
        XCTAssertFalse(woke2, "looking at it doesn't start it")
        XCTAssertEqual(chat.wakeCount, 1)
        XCTAssertEqual(rig.launcher.clients.count, programs, "no agent program started")
        try await paneSend("and once more", controller: controller, window: window)
        let back = await waitUntil(timeout: 5) { chat.phase == .ready && chat.wakeCount == 2 && rig.launcher.clients.count == programs + 1 }
        XCTAssertTrue(back)
    }

    // MARK: Folders

    func testAChatWorksInTheFolderPickedInPlainLanguage() async throws {
        let rig = paneRig()
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        let folder = try makePlainFolder("Notes Folder")
        AgentPaneController.testFolderPanelResult = folder
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        window.layoutIfNeeded()
        // (2026-12-16) Exactly four chips: agent, model, permissions, thinking. No folder or own-copy chip.
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.folderChip", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.copyChip", in: window))
        XCTAssertEqual(pane.composerCard.subviews.compactMap { ($0 as? AgentPanePillButton)?.identifier?.rawValue },
                       ["aere.agentPane.agentChip", "aere.agentPane.modelChip", "aere.agentPane.permissions", "aere.agentPane.options"])
        // (2026-12-29) Its folders are in one place, + ▸ Folder. None until the person picks one.
        XCTAssertNil(try paneOpenMenu("add", in: window).row("aere.agentPane.add.folder")?.item.badge)
        let none = try paneOpenMenu("workIn", in: window)
        XCTAssertEqual(none.rows.map(\.item.title), ["Open a Folder…"])

        // Open a Folder…: it is ticked, and the new chat starts again in it once the menu is closed.
        paneClick(try paneFind("aere.agentPane.workIn.choose", in: window), in: window)
        XCTAssertEqual(try paneOpenMenu("workIn", in: window).rows.filter(\.item.isOn).map(\.item.title), ["Notes Folder"])
        pane.closeMenu()
        let moved = await waitUntil(timeout: 5) {
            panes.chat?.phase == .ready && panes.chat?.workplace.folder?.standardizedFileURL == folder.standardizedFileURL
        }
        XCTAssertTrue(moved, "\(String(describing: panes.chat?.workplace))")
        XCTAssertEqual(panes.nextWorkplace, .sameFolder(folder))
        window.layoutIfNeeded()
        XCTAssertEqual(try paneOpenMenu("add", in: window).row("aere.agentPane.add.folder")?.item.badge, 1)
        XCTAssertEqual(try paneOpenFolderPage("Notes Folder", in: window).rows.map(\.item.title), ["Show in Finder", "Remove"], "not a git project: no own copy")
        pane.closeMenu()
        XCTAssertFalse(pane.composerCard.agentButton.isHidden)
        XCTAssertFalse(pane.composerCard.modelButton.isHidden)
        await paneSnapshot(window, "agent-pane-work-in-folder-light")

        XCTAssertEqual(rig.launcher.folders.last, .some(folder.standardizedFileURL), "the agent works in the folder")

        // The next new chat has no folder again: the folder is only listed as a recent one.
        XCTAssertEqual(AgentWorkplaceMemory.recentFolders.map(\.standardizedFileURL), [folder.standardizedFileURL])
        // Removed: an empty folder of its own (the empty chat starts again there), and the other is a click away.
        try paneOpenFolderPage("Notes Folder", in: window)
        paneClick(try paneFind("aere.agentPane.folder.remove", in: window), in: window)
        let left = try paneOpenMenu("workIn", in: window)
        XCTAssertEqual(left.row("aere.agentPane.workIn.recent.0")?.item.isOn, false)
        pane.closeMenu()
        XCTAssertEqual(panes.nextWorkplace, .none)
        _ = await waitUntil(timeout: 5) { panes.chat?.workplace == AgentChatWorkplace.none && panes.chat?.phase == .ready }
        let own = try XCTUnwrap(rig.launcher.folders.last ?? nil)
        XCTAssertTrue(AgentChatFolders.isOurs(own), "a folder of the chat's own: \(own.path)")
        XCTAssertEqual(panes.chats.count, 1, "the folder chat had no message: it gave way")

        // Picked from the recent ones, and Return at once, while the folder is still being looked at: the message goes to
        // the chat that works there. The folder then stays the chat's.
        _ = try paneOpenMenu("workIn", in: window)
        pane.composer.string = "hello"
        pane.composerDidChange()
        paneClick(try paneFind("aere.agentPane.workIn.recent.0", in: window), in: window)
        XCTAssertTrue(panes.workplacePickerIsChecking)
        pane.closeMenu()
        panes.sendFromComposer()
        let answered = await waitUntil(timeout: 10) { panes.chat?.phase == .ready && self.paneTranscriptText(controller).contains("You said: hello") }
        XCTAssertTrue(answered, paneTranscriptText(controller))
        XCTAssertEqual(panes.chat?.workplace.folder?.standardizedFileURL, folder.standardizedFileURL, "it didn't go to the chat without a folder")
        window.layoutIfNeeded()
        let started = try XCTUnwrap(panes.chat)
        await paneSnapshot(window, "agent-pane-chat-in-folder-dark")
        let page = try paneOpenFolderPage("Notes Folder", in: window)
        XCTAssertEqual(page.rows.map(\.item.title), ["Show in Finder", "New Chat in Another Folder"], "the one it began in can't leave it")
        AgentPaneController.testRevealsInFinder = false
        paneClick(try paneFind("aere.agentPane.folder.show", in: window), in: window)
        XCTAssertEqual(panes.revealedFolders, 1)

        // New Chat in Another Folder: a new chat without one, its folder menu open.
        try paneOpenFolderPage("Notes Folder", in: window)
        paneClick(try paneFind("aere.agentPane.folder.another", in: window), in: window)
        let asked = await waitUntil(timeout: 5) { panes.chat !== started && panes.openMenuName == "workIn" }
        XCTAssertTrue(asked)
        XCTAssertEqual(panes.nextWorkplace, .none, "no folder is ever picked for the person")
        pane.closeMenu()
        XCTAssertEqual(started.workplace.folder?.standardizedFileURL, folder.standardizedFileURL)

        // The search finds folders that aren't listed.
        let docs = try makePlainFolder("Docs Site")
        AgentFolderFinder.testFolders = { "Docs Site".localizedCaseInsensitiveContains($0) ? [docs] : [] }
        addTeardownBlock { MainActor.assumeIsolated { AgentFolderFinder.testFolders = nil } }
        let search = try paneOpenMenu("workIn", in: window)
        let box = try XCTUnwrap(search.searchBox)
        box.field.stringValue = "docs"
        search.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box))
        let found = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.agentPane.workIn.found.0", in: window) != nil }
        XCTAssertTrue(found)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.workIn.recent.0", in: window), "Notes Folder doesn't match")
        box.field.stringValue = "nowhere"
        search.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box))
        let saidSo = await waitUntil(timeout: 3) { search.rows.first?.item.title == "No folders found" }
        XCTAssertTrue(saidSo, "\(search.rows.map(\.item.title))")
        box.field.stringValue = "docs"
        search.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box))
        _ = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.agentPane.workIn.found.0", in: window) != nil }
        paneClick(try paneFind("aere.agentPane.workIn.found.0", in: window), in: window)
        pane.closeMenu()
        _ = await waitUntil(timeout: 5) { panes.chat?.workplace.folder?.lastPathComponent == "Docs Site" }
        XCTAssertEqual(panes.nextWorkplace, .sameFolder(docs))

        // A folder that's gone isn't offered again.
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(AgentWorkplaceMemory.recentFolders.map(\.lastPathComponent), ["Docs Site"])
    }

    /// (2026-12-29) A folder comes into a chat that goes on, from + ▸ Folder: at once, or once the agent's answer is done. Nothing of it
    /// is said in the message.
    func testAFolderJoinsAChatThatGoesOnAndLeavesItAgain() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let notes = try makePlainFolder("Notes Folder"), docs = try makePlainFolder("Docs Site")
        AgentPaneController.testFolderPanelResult = notes
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.testFolderPanelResult = nil } }
        AgentWorkplaceMemory.noteRecent(docs)
        let (controller, window) = try paneWindow()
        let agent = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController, pane = try paneView(controller)
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(panes.chat)

        try paneOpenMenu("workIn", in: window)
        paneClick(try paneFind("aere.agentPane.workIn.choose", in: window), in: window)
        let joined = await waitUntil(timeout: 5) { chat.folders.map(\.name) == ["Notes Folder"] }
        XCTAssertTrue(joined)
        await paneSnapshot(window, "agent-pane-folders-light")
        pane.closeMenu()
        XCTAssertTrue(panes.chat === chat, "the same chat")
        try await paneSend("read them", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(agent.folderChanges.map { $0.map(\.lastPathComponent) }, [["Notes Folder"]])
        XCTAssertEqual(agent.prompts.last?.count, agent.prompts.first?.count, "nothing is added to the message")

        // While the agent works: drawn as waiting, and given with the next message.
        try await paneSend("[slow] go on", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { chat.phase == .running && agent.prompts.count == 3 }
        let menu = try paneOpenMenu("workIn", in: window), row = try XCTUnwrap(menu.rows.first { $0.item.title == "Docs Site" })
        paneClick(row, in: window)
        let waits = await waitUntil(timeout: 5) { menu.rows.first { $0.item.title == "Docs Site" }?.item.isWaiting == true }
        XCTAssertTrue(waits)
        XCTAssertEqual(agent.folderChanges.count, 1, "never in the middle of an answer")
        await paneSnapshot(window, "agent-pane-folder-waits-dark")
        agent.endSlowTurn()
        let isInk = await waitUntil(timeout: 5) { menu.rows.first { $0.item.title == "Docs Site" }?.item.isWaiting == false }
        XCTAssertTrue(isInk, "the open menu follows")
        pane.closeMenu()

        // Out again: it stays in the list.
        try paneOpenFolderPage("Notes Folder", in: window)
        paneClick(try paneFind("aere.agentPane.folder.remove", in: window), in: window)
        XCTAssertEqual(chat.folders.map(\.name), ["Docs Site"])
        XCTAssertEqual(try paneOpenMenu("workIn", in: window).rows.first { $0.item.title == "Notes Folder" }?.item.isOn, false)
        pane.closeMenu()
        // Only a program that starts anew is surely without it: the conversation goes on in one.
        let isClosed = await waitUntil(timeout: 5) { agent.closed }
        XCTAssertTrue(isClosed)
        try await paneSend("and now", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let next = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertFalse(next === agent)
        XCTAssertEqual(next.loaded, [chat.agentSessionID])
        XCTAssertEqual(next.sessionOptions?.addedFolders.map(\.lastPathComponent), ["Docs Site"])
        XCTAssertEqual(next.prompts.count, 1)
        XCTAssertEqual(chat.addedFolders.map(\.name), ["Docs Site"])
        let count = rig.launcher.clients.count
        try await paneSend("and again", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(next.prompts.count, 2)
        XCTAssertEqual(rig.launcher.clients.count, count, "once")

        // Taken out while it answers: that answer goes on, said so, and then the program closes.
        try await paneSend("[slow] go on", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { chat.phase == .running && next.prompts.count == 3 }
        chat.removeFolder(docs)
        XCTAssertTrue(paneTranscriptText(controller).contains("can still use Docs Site until this answer is done"), paneTranscriptText(controller))
        XCTAssertFalse(next.closed)
        next.endSlowTurn()
        let isClosedToo = await waitUntil(timeout: 5) { next.closed && chat.phase == .resting }
        XCTAssertTrue(isClosedToo)
        XCTAssertEqual(chat.folders, [])
    }

    /// (2026-12-25) A new chat has no name in the header; its first words name it, and the agent's own title takes over, there and in
    /// the sidebar. The header never says what the agent does: the working line in the chat does.
    func testTheAgentsTitleNamesTheChat() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        window.layoutIfNeeded()
        XCTAssertTrue(pane.nameView.isHidden, "nothing to name yet")
        XCTAssertTrue(pane.headerLogo.isHidden)
        try await paneSend("please have a look at the export button, it does nothing", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        window.layoutIfNeeded()
        XCTAssertFalse(pane.nameView.isHidden)
        let chat = try XCTUnwrap(panes.chat), first = try XCTUnwrap(chat.title)
        XCTAssertEqual(pane.titleLabel.stringValue, first)
        XCTAssertFalse(first.lowercased().hasPrefix("please"), first)
        try XCTUnwrap(rig.launcher.clients.last).emitForTests(.title("Export button does nothing"))
        let named = await waitUntil(timeout: 3) { pane.titleLabel.stringValue == "Export button does nothing" }
        XCTAssertTrue(named, pane.titleLabel.stringValue)
        XCTAssertFalse(pane.titleLabel.isHidden)
        let listed = await waitUntil(timeout: 3) { ProjectSpaces.chatRow(of: chat).title == "Export button does nothing" }
        XCTAssertTrue(listed)
        await paneSnapshot(window, "agent-pane-agents-title-light")
    }

    func testOwnCopyIsAGitWorktreeThatGoesAwayWhenNothingChanged() async throws {
        let rig = paneRig()
        let project = try makeGitProject("site")
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        AgentPaneController.testFolderPanelResult = project
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        panePickFolder(controller)
        _ = await waitUntil(timeout: 10) { !panes.workplacePickerIsChecking && panes.nextWorkplace.folder != nil }
        XCTAssertEqual(panes.nextWorkplace.mode, .ownCopy, "its own copy by default")

        // The chat starts again in its own copy: a worktree on a new aere/… branch, outside the project.
        let ready = await waitUntil(timeout: 20) { panes.chat?.phase == .ready && panes.chat?.workplace.mode == .ownCopy }
        XCTAssertTrue(ready, "\(String(describing: panes.chat?.phase))")
        let chat = try XCTUnwrap(panes.chat)
        let copy = try XCTUnwrap(chat.workplace.copy)
        let branch = try XCTUnwrap(chat.workplace.branch)
        XCTAssertTrue(branch.hasPrefix("aere/claude-code-"), branch)
        XCTAssertTrue(copy.path.hasPrefix(copies.path), copy.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("README.md").path))
        XCTAssertEqual(rig.launcher.folders.last, .some(copy))
        XCTAssertTrue(try git(["worktree", "list"], in: project).contains(copy.path))
        window.layoutIfNeeded()
        // How the agent works there is on the folder's page, only for a git project.
        let page = try paneOpenFolderPage("site", in: window)
        XCTAssertEqual(page.row("aere.agentPane.workIn.ownCopy")?.item.isOn, true, "a git project offers its own copy")
        XCTAssertEqual(page.row("aere.agentPane.workIn.sameFolder")?.item.isOn, false)
        await paneSnapshot(window, "agent-pane-work-in-own-copy-menu-light")
        pane.closeMenu()
        await paneSnapshot(window, "agent-pane-work-in-own-copy-light")
        await paneSnapshot(window, "agent-pane-work-in-own-copy-dark")

        // Nothing changed: closing the chat removes the copy and its branch.
        AgentPaneController.testCopyAnswer = false
        // (2026-12-16) A lone new chat box: the pane's × ends it.
        paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
        let gone = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
        XCTAssertTrue(gone, "the unused copy went")
        // The branch goes right after the folder (`git worktree remove`, then `git branch -d`): wait for it too.
        let branchGone = await waitUntil(timeout: 10) {
            !((try? self.git(["branch", "--list", branch], in: project))?.contains(branch) ?? true)
        }
        XCTAssertTrue(branchGone, "its branch too")

        // A copy with uncommitted changes is kept when the person says so.
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        XCTAssertNil(panes.nextWorkplace.folder, "a new chat has no folder")
        panePickFolder(controller)
        _ = await waitUntil(timeout: 20) { panes.chat?.phase == .ready && panes.chat?.workplace.copy != nil }
        let second = try XCTUnwrap(panes.chat)
        let copy2 = try XCTUnwrap(second.workplace.copy)
        try "draft".write(to: copy2.appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)
        try await paneSend("write a draft", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) { panes.chat?.isNewChat == true }
        paneShowChat(controller, second)
        paneCloseChat(controller)
        let kept = await waitUntil(timeout: 10) { panes.keptCopies.contains(copy2) }
        XCTAssertTrue(kept)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy2.appendingPathComponent("draft.txt").path))

        // Commits stay on the branch when the copy goes.
        var withCommit = second.workplace
        _ = try git(["add", "-A"], in: copy2)
        _ = try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "Draft"], in: copy2)
        let state = await AgentWorktrees.state(of: withCommit)
        XCTAssertEqual(state, AgentWorktrees.CopyState(hasUncommittedChanges: false, hasCommits: true, exists: true,
                                                       branches: [try XCTUnwrap(withCommit.branch)]))
        try await AgentWorktrees.removeCopy(withCommit, discardChanges: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy2.path))
        XCTAssertTrue(try git(["branch", "--list", withCommit.branch ?? "-"], in: project).contains(withCommit.branch ?? "-"),
                      "the branch with its commit stays")
        withCommit.copy = project
        XCTAssertFalse(AgentWorktrees.isAereCopy(project), "a folder outside the copies folder is never removed")
    }

    func testACopyIsOnlyOfferedWithGitAndAereOffersApplesInstaller() async throws {
        let rig = paneRig()
        _ = rig
        let project = try makeGitProject("tools")
        AgentWorktrees.pretendNoGit = true
        AgentPaneController.testSkipsInstaller = true
        AgentPaneController.testFolderPanelResult = project
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        panePickFolder(controller)
        _ = await waitUntil(timeout: 5) { !panes.workplacePickerIsChecking && panes.nextWorkplace.folder != nil }
        XCTAssertEqual(panes.nextWorkplace.mode, .sameFolder, "without git the chat works in the folder itself")
        _ = await waitUntil(timeout: 5) { panes.chat?.workplace.folder != nil && panes.chat?.phase == .ready }
        // "Own copy" is off, with Apple's installer offered.
        let menu = try paneOpenFolderPage("tools", in: window)
        XCTAssertEqual(menu.row("aere.agentPane.workIn.ownCopy")?.item.isEnabled, false)
        let install = try paneFind("aere.agentPane.workIn.installTools", in: window)
        XCTAssertFalse(install.isHiddenOrHasHiddenAncestor)
        paneClick(install, in: window)
        XCTAssertEqual(panes.installToolsPresses, 1)

        // Plain helpers.
        XCTAssertEqual(AgentWorktrees.slug("Claude Code", fallback: "x"), "claude-code")
        XCTAssertEqual(AgentWorktrees.slug("  ../éé ", fallback: "x"), "x")
        XCTAssertEqual(AgentWorktrees.shortHash("/a/b"), AgentWorktrees.shortHash("/a/b"))
        XCTAssertNotEqual(AgentWorktrees.shortHash("/a/b"), AgentWorktrees.shortHash("/a/c"))
    }

    // MARK: Helpers

    func makePlainFolder(_ name: String) throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-folders-\(UUID().uuidString)", isDirectory: true)
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: parent) }
        return folder.standardizedFileURL
    }

    func makeGitProject(_ name: String) throws -> URL {
        let folder = try makePlainFolder(name)
        try "# \(name)\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try git(["init", "-q", "-b", "main"], in: folder)
        _ = try git(["add", "-A"], in: folder)
        _ = try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "First"], in: folder)
        // `git rev-parse --show-toplevel` answers with the real path (/private/var/… for /var/…).
        let top = try git(["rev-parse", "--show-toplevel"], in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: top, isDirectory: true).standardizedFileURL
    }

    @discardableResult
    func git(_ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.environment = AgentWorktrees.environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw NSError(domain: "git", code: Int(process.terminationStatus),
                                                                 userInfo: [NSLocalizedDescriptionKey: text]) }
        return text
    }
}
