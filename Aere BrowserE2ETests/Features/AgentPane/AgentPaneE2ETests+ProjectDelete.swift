@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Agent experience PR B) Deleting a project or a thread: at once, or (managing things) after the sheet or the question when
/// Undo can't bring everything back; the sheet's counts, the 8 s Undo with nothing removed meanwhile
/// (a crash then deletes nothing), the final delete (store, saved chats, keys, copies) at the timer, at window close and
/// at quit, the menus and the Command Bar. design.md "Deleting a project", mockups 10 and 11.
extension AgentPaneE2ETests {
    /// Waits for `condition` and fails the test when it never comes.
    private func soon(_ timeout: TimeInterval, line: UInt = #line, _ condition: @escaping () -> Bool) async {
        let came = await waitUntil(timeout: timeout, condition: condition)
        XCTAssertTrue(came, "waited \(timeout) s", line: line)
    }

    private func deleteProjectRig(_ name: String, folders: [URL]? = nil) throws -> (BrowserWindowController, NSWindow, Space) {
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectDeletion.resetForTests()
                BrowserWindowController.testDeleteAnswer = nil
                BrowserWindowController.testThreadDeleteAnswer = nil
                BrowserWindowController.projectDeletedToast?.removeFromSuperview()
                ProjectSpaces.resetForTests()
            }
        }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        if let folders {
            paneMakeProject(controller, space.id, folders: folders.map { paneFolder($0) }, name: name)
        } else {
            paneMakeProject(controller, space.id, folder: try makePlainFolder(name), name: name)
        }
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(space.id) != nil { paneRemoveProject(controller, space.id) } } }
        return (controller, window, space)
    }

    /// Starts one thread from + and waits for its first turn.
    private func deleteTestThread(_ controller: BrowserWindowController, _ spaceID: UUID, task: String) async throws -> AgentPaneChat {
        let panel = controller.projectDesk.threadsPanel
        panel.reduceMotion = { true }
        panel.newThreadButton.performClick(nil)
        let card = panel.newThreadCard
        card.taskField.stringValue = task
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: card.taskField))
        card.choose(.claude)
        card.startButton.performClick(nil)
        await soon(8) { !ProjectSpaces.threads(in: spaceID).isEmpty }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: spaceID).last)
        await soon(8) { thread.phase == .ready && thread.entries.count >= 2 }
        ProjectCoordinator.saveNow(thread)
        return thread
    }

    func testDeletingAProjectHidesItForEightSecondsAndUndoBringsItBack() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window, space) = try deleteProjectRig("Delete site")
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Write the FAQ")
        ProjectSpaces.setMuted(space.id, true)

        // The project menu ends with Delete Project…; a thread is working, so the sheet asks, with exact counts.
        XCTAssertTrue(thread.deliver("[slow] keep at it", from: nil))
        await soon(4) { thread.isAtWork }
        let menu = try XCTUnwrap(controller.projectMenu(space.id))
        XCTAssertEqual(menu.items.last?.title, "Delete Project…")
        XCTAssertEqual(menu.items.last?.identifier?.rawValue, "aere.menu.project.delete")
        var asked: ProjectDeletion.Summary?
        BrowserWindowController.testDeleteAnswer = { summary in asked = summary; return nil }
        controller.deleteProject(space.id)
        await soon(4) { asked != nil }
        let summary = try XCTUnwrap(asked)
        XCTAssertEqual(summary.name, "Delete site")
        XCTAssertEqual(summary.threads, 1)
        XCTAssertEqual(summary.deletes.prefix(2), ["The coordinator chat", "1 thread and its chat"])
        XCTAssertEqual(summary.deletes.last, "Its reports")
        XCTAssertNil(summary.copiesHeading, "a plain folder: no copies")
        let sheet = try XCTUnwrap(BrowserWindowController.lastDeleteSheet).content
        XCTAssertEqual(sheet.titleLabel.stringValue, "Delete “Delete site”?")
        XCTAssertEqual(sheet.accessibilityIdentifier(), "aere.projectDelete")
        XCTAssertEqual(sheet.deleteButton.accessibilityIdentifier(), "aere.projectDelete.confirm")
        XCTAssertEqual(sheet.keepLines.map(\.stringValue), summary.keeps)
        XCTAssertEqual(sheet.warningLabel?.stringValue, "1 thread is working. It'll be stopped.")
        XCTAssertNotNil(AereProjects.project(space.id), "Cancel deletes nothing")

        // Delete: gone from every list at once, its chats stop, nothing removed from the store or the disk.
        XCTAssertEqual(ProjectDeletion.undoSeconds, 8)
        ProjectDeletion.undoSeconds = 60  // (a slow machine must not run out of Undo here)
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(4) { AereProjects.project(space.id) == nil }
        XCTAssertNil(AereProjects.project(space.id))
        XCTAssertFalse(AereProjects.list(profileID: space.profileID).contains { $0.id == space.id })
        XCTAssertNil(controller.openProject, "the page goes back to plain chats")
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty, "its threads stop")
        XCTAssertEqual(thread.phase, .closed)
        let toast = try XCTUnwrap(BrowserWindowController.projectDeletedToast)
        XCTAssertEqual(toast.message, "Deleted Delete site")
        XCTAssertNotNil(driver.findView(identifier: "aere.projectDelete.undo", in: window))
        XCTAssertEqual(toast.undoTitle, "Undo · 60")
        await paneSnapshot(window, "project-deleted-toast-light")
        await paneSnapshot(window, "project-deleted-toast-dark")
        let stored = await controller.workspace.store?.projects() ?? []
        XCTAssertTrue(stored.contains { $0.id == space.id }, "nothing is removed during the 8 s")
        XCTAssertFalse(ProjectChatStore.records(in: space.id).isEmpty)
        XCTAssertEqual(AereProjects.openProject(in: space.id), space.id, "its keys stay until the delete is final")

        // Undo: back exactly, its thread asleep (a saved row).
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.projectDelete.undo", in: window) as? NSButton)
        undo.performClick(nil)
        XCTAssertNotNil(AereProjects.project(space.id))
        XCTAssertTrue(ProjectDeletion.pending.isEmpty)
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty, "Undo leaves the agents' copies alone")
        XCTAssertNil(toast.superview)
        XCTAssertEqual(controller.openProject?.id, space.id, "its page is back")
        XCTAssertTrue(ProjectSpaces.isMuted(space.id))
        controller.refreshProjectDesk()
        let rows = controller.projectDesk.threadsPanel.shownRows
        XCTAssertEqual(rows.map(\.id.key), [thread.projectKey], "the thread is back")
        XCTAssertNotEqual(rows.first?.group, .working, "asleep, not working")
        _ = rig
    }

    func testADeleteBecomesFinalAfterTheUndoAndForgetsItsKeys() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, _, space) = try deleteProjectRig("Final site")
        _ = try await paneCoordinator(controller, space.id)
        _ = try await deleteTestThread(controller, space.id, task: "Check the links")
        ProjectSpaces.setMuted(space.id, true)
        ProjectDeletion.undoSeconds = 2
        BrowserWindowController.testDeleteAnswer = { _ in XCTFail("nothing is lost, so nothing is asked"); return nil }
        controller.deleteProject(space.id)
        await soon(4) { !ProjectDeletion.pending.isEmpty }
        XCTAssertNil(BrowserWindowController.lastDeleteSheet)
        let toast = try XCTUnwrap(BrowserWindowController.projectDeletedToast)
        await soon(6) { ProjectDeletion.pending.isEmpty && toast.superview == nil }
        XCTAssertTrue(ProjectDeletion.pending.isEmpty)
        XCTAssertNil(AereProjects.project(space.id))
        XCTAssertFalse(AereProjects.hidden.contains(space.id))
        XCTAssertTrue(ProjectChatStore.records(in: space.id).isEmpty, "its saved chats go")
        XCTAssertNil(AereProjects.openProject(in: space.id), "aere.projects.openIn forgets it")
        XCTAssertFalse(ProjectSpaces.isMuted(space.id), "and the muted list")
        var stored: [ProjectRecord] = []
        for _ in 0..<40 {
            stored = await controller.workspace.store?.projects() ?? []
            if !stored.contains(where: { $0.id == space.id }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(stored.contains { $0.id == space.id }, "the store row goes")
        XCTAssertNil(toast.superview, "the toast goes with the Undo")
        // Undo after the end does nothing.
        XCTAssertFalse(ProjectDeletion.undo(space.id))
        _ = rig
    }

    func testACrashDuringTheUndoDeletesNothing() async throws {
        let rig = paneRig()
        let (controller, _, space) = try deleteProjectRig("Crash site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        ProjectDeletion.undoSeconds = 60
        ProjectCoordinator.saveNow(coordinator)
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(4) { !ProjectDeletion.pending.isEmpty }
        // Hidden in memory only: what a relaunch reads is all still there.
        XCTAssertTrue(AereProjects.hidden.contains(space.id))
        let stored = await controller.workspace.store?.projects() ?? []
        let record = try XCTUnwrap(stored.first { $0.id == space.id }, "the store still has it")
        XCTAssertEqual(record.name, "Crash site")
        XCTAssertNotNil(ProjectChatStore.coordinatorRecord(in: space.id), "its coordinator chat is still saved")
        XCTAssertEqual(AereProjects.openProject(in: space.id), space.id)
        // A relaunch starts with nothing hidden: the project is back.
        let pending = ProjectDeletion.pending[space.id]
        pending?.timer?.cancel()
        ProjectDeletion.resetForTests()
        XCTAssertNotNil(AereProjects.project(space.id), "after a crash the project is back")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
    }

    func testClosingTheWindowOrQuittingMakesTheDeleteFinal() async throws {
        let rig = paneRig()
        let (controller, window, space) = try deleteProjectRig("Close site")
        ProjectDeletion.undoSeconds = 60
        _ = try await paneCoordinator(controller, space.id)
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(4) { !ProjectDeletion.pending.isEmpty }
        // Another window's delete stays pending; this window's goes for good.
        ProjectDeletion.finishAll(in: NSWindow())
        XCTAssertFalse(ProjectDeletion.pending.isEmpty)
        ProjectDeletion.finishAll(in: window)
        XCTAssertTrue(ProjectDeletion.pending.isEmpty)
        XCTAssertNil(AereProjects.project(space.id))

        // At quit: every pending delete.
        let other = paneMakeProject(controller, space.id, folders: [], name: "Quit site")
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(other.id)
        await soon(4) { !ProjectDeletion.pending.isEmpty }
        ProjectDeletion.finishAll()
        XCTAssertTrue(ProjectDeletion.pending.isEmpty)
        XCTAssertNil(AereProjects.project(other.id))
        _ = rig
    }

    /// (Managing things) At rest it goes at once, with Undo; at work it asks in place first.
    func testDeletingAThreadAsksOnlyWhenItWorksAndCanBeUndone() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window, space) = try deleteProjectRig("Thread site")
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = thread.projectKey
        let session = try XCTUnwrap(thread.agentSessionID)
        controller.refreshProjectDesk()
        let panel = controller.projectDesk.threadsPanel
        XCTAssertEqual(panel.shownRows.count, 1)
        XCTAssertEqual(controller.threadRowMenu(.live(key))?.items.last?.title, "Delete Thread", "at rest it goes at once")

        XCTAssertTrue(thread.deliver("[slow] keep at it", from: nil))
        await soon(4) { thread.isAtWork }
        let menu = try XCTUnwrap(controller.threadRowMenu(.live(key)))
        XCTAssertEqual(menu.items.last?.title, "Delete Thread…")
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .rename, .delete]), [])
        // Cancel in the confirm: nothing happens.
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testThreadDeleteAnswer = false
        BrowserWindowController.lastThreadDeleteConfirm = nil
        controller.deleteThread(key, anchor: nil)
        await soon(4) { BrowserWindowController.lastThreadDeleteConfirm != nil }
        XCTAssertEqual(BrowserWindowController.lastThreadDeleteConfirm?.questionLabel.stringValue,
                       "Delete t1? Claude Code is working on it. Undo brings the chat back, but not this work. Its artifacts stay.")
        XCTAssertTrue(ProjectDeletion.pendingThreads.isEmpty)
        XCTAssertEqual(panel.shownRows.count, 1)

        BrowserWindowController.testThreadDeleteAnswer = true
        controller.deleteThread(key, anchor: nil)
        await soon(4) { ProjectDeletion.isHidden(thread: key) }
        controller.refreshProjectDesk()
        XCTAssertTrue(panel.shownRows.isEmpty, "the row goes at once")
        XCTAssertEqual(thread.phase, .closed)
        XCTAssertNotNil(ProjectChatStore.record(key), "its saved chat stays during the Undo")
        XCTAssertEqual(BrowserWindowController.projectDeletedToast?.message, "Deleted t1")
        XCTAssertTrue(ProjectDeletion.undoThread(key))
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.shownRows.map(\.id), [.saved(key)], "back, asleep")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty, "Undo leaves the agent's copy alone")

        // Final: its saved chat goes, then the agent's own copy; the project stays. Asleep, nothing is asked.
        ProjectDeletion.undoSeconds = 0.2
        BrowserWindowController.testThreadDeleteAnswer = false
        controller.deleteThread(key, anchor: nil)
        await soon(4) { ProjectChatStore.record(key) == nil }
        XCTAssertNil(BrowserWindowController.lastThreadDeleteConfirm)
        await soon(8) { rig.launcher.deletedSessions.contains(session) }
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertTrue(ProjectDeletion.isHidden(session: session, kind: .claude), "never listed again, even if the agent lists it")
        XCTAssertTrue(ProjectDeletion.pendingThreads.isEmpty)
        XCTAssertNil(ProjectChatStore.record(key))
        XCTAssertNotNil(AereProjects.project(space.id))
        controller.refreshProjectDesk()
        XCTAssertTrue(panel.shownRows.isEmpty)
    }

    /// (Review 5) The fake as it is: Claude Code keeps no saved session, so Undo can't bring its memory of a chat back. A
    /// thread at rest asks first, says so, and its toast says the agent keeps its own copy.
    func testDeletingAThreadItsAgentCantReopenAsksAndSaysWhatStays() async throws {
        let rig = paneRig()
        let (controller, _, space) = try deleteProjectRig("No session site")
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = thread.projectKey
        XCTAssertFalse(thread.isAtWork, "at rest")
        controller.refreshProjectDesk()
        let menu = try XCTUnwrap(controller.threadRowMenu(.live(key)))
        XCTAssertEqual(menu.items.last?.title, "Delete Thread…", "its agent can't reopen it, so it asks")
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.lastThreadDeleteConfirm = nil
        BrowserWindowController.testThreadDeleteAnswer = true
        try press("aere.menu.thread.delete", in: menu)
        await soon(4) { ProjectDeletion.isHidden(thread: key) }
        XCTAssertEqual(BrowserWindowController.lastThreadDeleteConfirm?.questionLabel.stringValue,
                       "Delete t1? Claude Code has no saved session of it. Undo brings the chat back, but Claude Code starts over "
                       + "from a summary. Its artifacts stay.")
        XCTAssertEqual(BrowserWindowController.projectDeletedToast?.message, "Deleted t1. Claude Code keeps its own copy.")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
    }

    /// (Review 5) The same for a project: the sheet says its chat's agent has no saved session and keeps its own copies,
    /// and so does the toast.
    func testDeletingAProjectWhoseAgentCantReopenItsChatsAsksAndSaysWhatStays() async throws {
        let rig = paneRig()
        let (controller, _, space) = try deleteProjectRig("No session project")
        _ = try await paneCoordinator(controller, space.id)
        _ = try await deleteTestThread(controller, space.id, task: "Write the FAQ")
        var asked: ProjectDeletion.Summary?
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testDeleteAnswer = { summary in asked = summary; return true }
        let menu = try XCTUnwrap(controller.projectMenu(space.id))
        try press("aere.menu.project.delete", in: menu)
        await soon(4) { AereProjects.project(space.id) == nil }
        let summary = try XCTUnwrap(asked, "nothing works, but it asks: Undo can't bring the agent's memory back")
        XCTAssertEqual(summary.unsaved, 1)
        let sheet = try XCTUnwrap(BrowserWindowController.lastDeleteSheet).content
        XCTAssertEqual(sheet.warningLabel?.stringValue, "1 chat's agent has no saved session: after Undo it starts over from a summary.")
        XCTAssertEqual(sheet.keepLines.map(\.stringValue), ["Your folders and everything in them", "Branches the threads made (aere/…) in your repos",
                                                            "Claude Code’s own copies of its chats"])
        XCTAssertEqual(BrowserWindowController.projectDeletedToast?.message, "Deleted No session project. Claude Code keeps its own copy.")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
    }

    /// (Managing things) The coordinator's cards and the reports about a deleted thread go with it, and come back with Undo.
    func testADeletedThreadsCardsAndReportsGoAndComeBack() async throws {
        _ = paneRig()
        let (controller, _, space) = try deleteProjectRig("Cards site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = thread.projectKey
        ProjectSpaces.addReport(from: thread, text: "The export works again.")
        XCTAssertTrue(ProjectSpaces.reports[space.id]?.contains { $0.chatKey == key } ?? false)
        func cards() -> Int {
            coordinator.entries.count { if case .card(let card) = $0.kind { card.thread == key } else { false } }
        }
        let before = cards()
        XCTAssertGreaterThan(before, 0, "the thread has a card in the coordinator's chat")
        ProjectDeletion.undoSeconds = 60
        XCTAssertTrue(ProjectDeletion.beginThread(key, in: controller.window))
        XCTAssertEqual(cards(), 0)
        ProjectCoordinator.saveNow(coordinator)
        XCTAssertTrue(try XCTUnwrap(ProjectChatStore.record(coordinator.projectKey)).entries.contains { $0.card?.thread == key },
                      "a crash now loses nothing")
        XCTAssertTrue(ProjectDeletion.undoThread(key))
        XCTAssertEqual(cards(), before)

        XCTAssertTrue(ProjectDeletion.beginThread(key, in: controller.window))
        ProjectDeletion.finishThread(key)
        XCTAssertEqual(cards(), 0)
        XCTAssertFalse(ProjectSpaces.reports[space.id]?.contains { $0.chatKey == key } ?? false)
        ProjectCoordinator.saveNow(coordinator)
        XCTAssertFalse(try XCTUnwrap(ProjectChatStore.record(coordinator.projectKey)).entries.contains { $0.card?.thread == key })
    }

    /// (Managing things) "Start a New Coordinator Chat": the old one goes with Undo; its threads stay.
    func testANewCoordinatorChatReplacesTheOldOneAndUndoBringsItBack() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, _, space) = try deleteProjectRig("Fresh site")
        let fresh = try XCTUnwrap(controller.projectMenu(space.id)?.item(withIdentifier: "aere.menu.project.newCoordinator"))
        XCTAssertFalse(fresh.isEnabled, "there is none yet: greyed, as everything a menu can't do now")
        let old = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = old.projectKey
        let session = try XCTUnwrap(old.agentSessionID)
        ProjectCoordinator.saveNow(old)
        ProjectDeletion.undoSeconds = 60
        try press("aere.menu.project.newCoordinator", in: try XCTUnwrap(controller.projectMenu(space.id)))
        await soon(4) { ProjectDeletion.isHidden(thread: key) }
        XCTAssertNil(ProjectChatStore.coordinatorRecord(in: space.id), "its page starts empty")
        XCTAssertNotEqual(thread.phase, .closed, "the threads go on")
        let undo = try XCTUnwrap(controller.undoToasts.last)
        XCTAssertEqual(undo.message, "Deleted the old coordinator chat")
        undo.onUndo?()
        XCTAssertEqual(ProjectChatStore.coordinatorRecord(in: space.id)?.key, key, "Undo brings it back")
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)

        // Written in the new one: the old one can't come back beside it, so its delete is final.
        controller.startNewCoordinatorChat(in: space.id)
        await soon(4) { ProjectDeletion.isHidden(thread: key) }
        let new = try await paneCoordinator(controller, space.id, message: "Plan it again")
        XCTAssertNotEqual(new.projectKey, key)
        await soon(8) { ProjectChatStore.record(key) == nil && rig.launcher.deletedSessions.contains(session) }
        XCTAssertTrue(controller.undoToasts.isEmpty)
    }

    /// (Review M2) The coordinator can't see, read or wake a thread whose Undo is still offered, and nothing saves it
    /// again once it is gone.
    func testTheCoordinatorCantWakeAThreadBeingDeleted() async throws {
        let rig = paneRig()
        let (controller, _, space) = try deleteProjectRig("Wake site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = thread.projectKey
        let project = try XCTUnwrap(AereProjects.project(space.id))
        XCTAssertTrue(controller.contextModel(for: project).about.hasSuffix("1 thread"))
        ProjectDeletion.undoSeconds = 60
        XCTAssertTrue(ProjectDeletion.beginThread(key, in: controller.window))
        XCTAssertFalse(ProjectDeletion.beginThread(key, in: controller.window), "once")
        let record = try XCTUnwrap(ProjectChatStore.record(key))

        let mcp = try projectMCP(coordinator)
        let list = await projectCall(mcp, "list_threads")
        XCTAssertFalse(list.text.contains("t1 ·"), list.text)
        let read = await projectCall(mcp, "read_thread", ["thread": "t1"])
        XCTAssertTrue(read.isError, read.text)
        let sent = await projectCall(mcp, "message_thread", ["thread": "t1", "text": "Are you there?"])
        XCTAssertTrue(sent.isError, sent.text)
        XCTAssertNil(controller.agentPaneController.reopenProjectChat(record, shows: false))
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty, "nothing woke it")
        XCTAssertTrue(controller.contextModel(for: project).about.hasSuffix("0 threads"))

        ProjectDeletion.finishThread(key)
        ProjectChatStore.save(record)
        XCTAssertNil(ProjectChatStore.record(key), "a late save doesn't bring it back")
        // (Review M1) What quitting waits for: the file is gone when this returns.
        ProjectChatStore.flushNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectChatStore.folder.appendingPathComponent("\(key.uuidString).json").path))
        _ = rig
    }

    /// (Play-test) The pane's recent chats forget a deleted thread and project too: their rows showed up under the
    /// sidebar's "Chats", during the Undo and after it.
    func testADeletedProjectsChatsDontComeBackAmongTheRecentOnes() async throws {
        _ = paneRig()
        let (controller, _, space) = try deleteProjectRig("Recent site")
        let saved = AgentPaneRecentChats.load()
        let last = AgentPaneLastChat.load()
        addTeardownBlock { MainActor.assumeIsolated {
            AgentPaneRecentChats.clear()
            for chat in saved.reversed() { AgentPaneRecentChats.record(chat) }
            if let last { AgentPaneLastChat.save(last) } else { AgentPaneLastChat.clear() }
        } }
        AgentPaneRecentChats.clear()
        _ = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let threadSession = try XCTUnwrap(thread.agentSessionID)
        func save(_ session: String, project: UUID?) {
            var row = AgentPaneLastChat(kind: .claude, sessionID: session, cwd: nil, title: session)
            row.spaceID = project
            row.profileID = space.profileID
            AgentPaneLastChat.save(row)
        }
        save("outside", project: nil)
        save("of-the-project", project: space.id)
        save(threadSession, project: space.id)
        func listed() -> Set<String> {
            controller.refreshProjectDesk()
            return Set((controller.rootView.sidebar.projectSection.model?.chats ?? []).compactMap {
                if case .recent(let row) = $0.id { row.sessionID } else { nil }
            })
        }
        ProjectDeletion.undoSeconds = 60
        XCTAssertTrue(ProjectDeletion.beginThread(thread.projectKey, in: controller.window))
        XCTAssertTrue(ProjectDeletion.isHidden(try XCTUnwrap(AgentPaneRecentChats.load().first { $0.sessionID == threadSession })))
        ProjectDeletion.finishThread(thread.projectKey)
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == threadSession })
        XCTAssertNil(AgentPaneLastChat.load(), "it was the last chat")

        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(4) { ProjectDeletion.pending[space.id] != nil }
        XCTAssertEqual(listed(), ["outside"], "hidden during the Undo")
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == "of-the-project" }, "but still saved")
        ProjectDeletion.finish(space.id)
        XCTAssertEqual(listed(), ["outside"])
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.spaceID == space.id })
    }

    /// (Review M5, L1) Two deletes within the 8 s: each keeps its own toast and Undo.
    func testTwoDeletesEachKeepTheirUndo() async throws {
        let rig = paneRig()
        let (controller, window, space) = try deleteProjectRig("First site")
        let second = AereProjects.create(name: "Second site", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: space.profileID)
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(second.id) } }
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(4) { ProjectDeletion.pending[space.id] != nil }
        controller.deleteProject(second.id)
        await soon(4) { ProjectDeletion.pending[second.id] != nil }
        window.layoutIfNeeded()
        let toasts = controller.undoToasts
        XCTAssertEqual(toasts.map(\.message), ["Deleted First site", "Deleted Second site"])
        XCTAssertEqual(toasts.map(\.row), [0, 1])
        XCTAssertFalse(toasts[0].frame.intersects(toasts[1].frame), "one above the other")
        await paneSnapshot(window, "project-deleted-two-toasts-light")
        toasts[0].onUndo?()
        XCTAssertNotNil(AereProjects.project(space.id), "the first can still be undone")
        XCTAssertNil(AereProjects.project(second.id))
        // Final already: the toast says so.
        ProjectDeletion.finish(second.id)
        toasts[1].onUndo?()
        XCTAssertEqual(controller.rootView.pageNotice.message, "Already deleted")
        _ = rig
    }

    /// (Review M3, M4, L5) Threads of a project with a git folder and a plain one work in a workbench. A copy in it is
    /// listed, stays through the Undo, and moves to the kept folder when the delete is final.
    func testAWorkbenchCopyIsListedStaysThroughTheUndoAndIsKept() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let copies = useDeleteCopiesFolder()
        let app = try makeGitProject("keep-app")
        let notes = try makePlainFolder("keep-notes")
        let (controller, _, space) = try deleteProjectRig("Bench site", folders: [app, notes])
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let copy = try XCTUnwrap(thread.workplace.parts?.first { $0.ownCopy }?.entry)
        let bench = try XCTUnwrap(thread.workplace.workbench)
        try "new\n".write(to: copy.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)

        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(8) { !ProjectDeletion.pending.isEmpty }
        let summary = try XCTUnwrap(BrowserWindowController.lastDeleteSheet).content.summary
        XCTAssertEqual(summary.copies.map(\.url.path), [copy.standardizedFileURL.path], "the copy, not the workbench")
        XCTAssertEqual(summary.copies.map(\.files), [1])
        XCTAssertEqual(BrowserWindowController.projectDeletedToast?.message, "Deleted Bench site · 1 copy kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("NOTES.md").path), "still there during the Undo")
        XCTAssertEqual(BrowserWindowController.placesNow(of: summary.copies.map(\.url)).map(\.path), [copy.standardizedFileURL.path])

        ProjectDeletion.finish(space.id)
        await soon(10) { !ProjectDeletion.isSettling }
        let moved = try XCTUnwrap(BrowserWindowController.placesNow(of: summary.copies.map(\.url)).first, "Show in Finder finds it")
        XCTAssertTrue(moved.path.hasPrefix(ProjectDeletion.keptRoot.path), moved.path)
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("NOTES.md"), encoding: .utf8), "new\n")
        XCTAssertTrue(try git(["status", "--porcelain"], in: moved).contains("NOTES.md"), "git works in it")
        XCTAssertTrue(try git(["worktree", "list"], in: app).contains(moved.lastPathComponent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.path), "the empty workbench goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: notes.path), "the linked folder stays")
        _ = (rig, copies)
    }

    /// (Review M3) A thread's uncommitted work isn't left behind unsaid: the toast says it is kept, and it moves. With
    /// nothing uncommitted the copy goes, as when any chat closes, but only once the Undo is over.
    func testDeletingAThreadKeepsItsUncommittedWork() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        _ = useDeleteCopiesFolder()
        let app = try makeGitProject("thread-app")
        let (controller, _, space) = try deleteProjectRig("Copy site", folders: [app])
        _ = try await paneCoordinator(controller, space.id)
        let dirty = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let copy = try XCTUnwrap(dirty.workplace.copy)
        try "new\n".write(to: copy.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testThreadDeleteAnswer = true
        controller.deleteThread(dirty.projectKey, anchor: nil)
        await soon(8) { ProjectDeletion.isHidden(thread: dirty.projectKey) }
        XCTAssertNil(BrowserWindowController.lastThreadDeleteConfirm, "nothing is lost, so nothing is asked")
        XCTAssertEqual(BrowserWindowController.projectDeletedToast?.message, "Deleted t1 · 1 copy kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        ProjectDeletion.finishThread(dirty.projectKey)
        await soon(10) { !ProjectDeletion.isSettling }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        let moved = try XCTUnwrap(ProjectDeletion.keptPlaces[copy.standardizedFileURL.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent("NOTES.md").path))

        let clean = try await deleteTestThread(controller, space.id, task: "Check the links")
        let cleanCopy = try XCTUnwrap(clean.workplace.copy)
        XCTAssertTrue(ProjectDeletion.beginThread(clean.projectKey, in: controller.window))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cleanCopy.path), "nothing goes during the Undo")
        let saved = AgentSavedCopy(url: cleanCopy, place: .working, project: "app", date: nil)
        XCTAssertEqual(AgentSavedCopies.use(of: saved), .undo, "Settings doesn't remove it either")
        ProjectDeletion.finishThread(clean.projectKey)
        await soon(10) { !ProjectDeletion.isSettling }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cleanCopy.path))
        _ = rig
    }

    /// (R2-1) A copy the person chose not to keep, that the agent changed after the sheet showed it, is kept all the same.
    func testACopyThatChangedSinceTheSheetIsKeptWhateverTheBoxSays() async throws {
        let rig = paneRig()
        _ = useDeleteCopiesFolder()
        let app = try makeGitProject("changed-app")
        let (controller, _, space) = try deleteProjectRig("Changed copies", folders: [app])
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let copy = try XCTUnwrap(thread.workplace.copy)
        try "new\n".write(to: copy.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testDeleteAnswer = { _ in false }
        controller.deleteProject(space.id)
        await soon(8) { !ProjectDeletion.pending.isEmpty }
        let summary = try XCTUnwrap(BrowserWindowController.lastDeleteSheet).content.summary
        XCTAssertEqual(summary.copies.map(\.files), [1])
        for name in ["A.md", "B.md", "C.md"] { try "more\n".write(to: copy.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        ProjectDeletion.finish(space.id)
        await soon(10) { !ProjectDeletion.isSettling }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        let moved = try XCTUnwrap(ProjectDeletion.keptPlaces[copy.standardizedFileURL.path], "kept, not removed")
        for name in ["NOTES.md", "A.md", "B.md", "C.md"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent(name).path), name)
        }
        _ = rig
    }

    /// At quit nothing can wait for git, so nothing can tell whether a listed copy changed since the sheet: it is kept
    /// (moved) when `finishAll` returns, even with the box off (R2-1).
    func testQuittingSettlesTheListedCopiesAtOnce() async throws {
        let rig = paneRig()
        _ = useDeleteCopiesFolder()
        let app = try makeGitProject("quit-app")
        let (controller, _, space) = try deleteProjectRig("Quit copies", folders: [app])
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let copy = try XCTUnwrap(thread.workplace.copy)
        try "new\n".write(to: copy.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testDeleteAnswer = { _ in false }
        controller.deleteProject(space.id)
        await soon(8) { !ProjectDeletion.pending.isEmpty }
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        ProjectDeletion.finishAll()
        XCTAssertFalse(ProjectDeletion.isSettling)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        let moved = try XCTUnwrap(ProjectDeletion.keptPlaces[copy.standardizedFileURL.path], "kept, not removed")
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("NOTES.md"), encoding: .utf8), "new\n")
        XCTAssertTrue(try git(["worktree", "list"], in: app).contains(moved.lastPathComponent), "git's record followed it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("README.md").path))
        _ = rig
    }

    private func useDeleteCopiesFolder() -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("aere-delete-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = base.appendingPathComponent("copies", isDirectory: true)
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: base)
        }
        return base
    }

    func testTheCommandBarAndTheArchivedListOfferDelete() throws {
        let (controller, _, space) = try deleteProjectRig("Bar site")
        CommandBarSuggestion.projects = [(id: space.id, name: "Bar site", icon: .stamp(.star, .ink))]
        addTeardownBlock { MainActor.assumeIsolated { CommandBarSuggestion.projects = [] } }
        func bar(_ text: String) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: [], searchTemplate: "https://example.com/?q=%s")
        }
        let rows = bar("delete project")
        let row = try XCTUnwrap(rows.first { $0.action == .deleteProject(space.id) })
        XCTAssertEqual(row.subtitle, "Delete project…")
        XCTAssertTrue(bar("delete bar").contains { $0.action == .deleteProject(space.id) })
        XCTAssertFalse(bar("delete zebra").contains { $0.action == .deleteProject(space.id) })

        AereProjects.edit(space.id) { $0.isArchived = true }
        let archived = controller.archivedProjectsMenu()
        XCTAssertTrue(archived.items.contains { $0.identifier?.rawValue == "aere.menu.project.delete.\(space.id.uuidString)" })
    }

    /// Every line of the fullest sheet fits, in order and without overlaps (mockup 10).
    func testTheDeleteSheetLaysOutEveryLine() async throws {
        let copies = [ProjectDeletion.Copy(label: "t3 · Fix export", files: 4, url: URL(fileURLWithPath: "/tmp/a")),
                      ProjectDeletion.Copy(label: "t4 · Write the FAQ", files: 1, url: URL(fileURLWithPath: "/tmp/b"))]
        let summary = ProjectDeletion.Summary(projectID: UUID(), name: "Aere Site", threads: 4, allowedRules: 3, working: 2,
                                              copies: copies, artifacts: (count: 6, bytes: 12_000_000))
        let sheet = ProjectDeleteSheetController(summary: summary, icon: .stamp(.star, .ink)).content
        let size = sheet.fittingSize(width: ProjectDeleteSheetView.width)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = sheet
        window.orderFront(nil)
        defer { window.close() }
        window.layoutIfNeeded()
        var lines: [NSView] = [sheet.titleLabel]
        lines += sheet.deleteLines
        lines += sheet.keepLines
        if let warning = sheet.warningLabel { lines.append(warning) }
        if let heading = sheet.copiesHeading { lines.append(heading) }
        lines += sheet.copyLines
        if let box = sheet.keepCopiesBox { lines.append(box) }
        XCTAssertEqual(lines.count, 12, "title, 4 that go, 2 that stay, the warning, the copies and the box")
        for (above, below) in zip(lines, lines.dropFirst()) {
            XCTAssertLessThanOrEqual(above.frame.maxY, below.frame.minY, "\(above) over \(below)")
        }
        for line in lines {
            XCTAssertLessThanOrEqual(line.fittingSize.width, line.frame.width + 0.5, "cut off: \(line)")
            XCTAssertTrue(sheet.bounds.contains(line.frame))
        }
        for button in [sheet.cancelButton, sheet.deleteButton] {
            XCTAssertTrue(sheet.bounds.contains(button.frame))
            XCTAssertGreaterThan(button.frame.minY, lines.last!.frame.maxY)
        }
        XCTAssertLessThan(sheet.cancelButton.frame.maxX, sheet.deleteButton.frame.minX)
        XCTAssertTrue(sheet.keepCopies, "on by default")
        await paneSnapshot(window, "project-delete-sheet-light")
        await paneSnapshot(window, "project-delete-sheet-dark")

        let confirm = ItemDeleteConfirm(question: "Delete t3? Its artifacts stay.", identifier: "aere.threadDelete")
        window.contentView = confirm.view
        window.setContentSize(NSSize(width: 300, height: 92))
        await paneSnapshot(window, "thread-delete-confirm-light")
        let long = ItemDeleteConfirm(question: ProjectDeletion.threadQuestion("t3", agent: "Claude Code", loss: .work, files: 4),
                                     identifier: "aere.threadDelete")
        XCTAssertGreaterThan(long.questionLabel.frame.height, confirm.questionLabel.frame.height, "a second line has room")
        XCTAssertGreaterThan(long.deleteButton.frame.minY, long.questionLabel.frame.maxY)
        XCTAssertLessThanOrEqual(long.deleteButton.frame.maxY, long.view.frame.height)
        window.setContentSize(long.view.frame.size)
        window.contentView = long.view
        await paneSnapshot(window, "thread-delete-confirm-files-light")
    }

    // MARK: Second review

    /// What runs in the background counts: a coordinator has no hold for it, and a thread's ends after `maxBackgroundWait`.
    func testWorkInTheBackgroundAsksBeforeACoordinatorOrAnOverdueThreadGoes() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, _, space) = try deleteProjectRig("Background site")
        let limit = AgentPaneChat.maxBackgroundWait
        defer { AgentPaneChat.maxBackgroundWait = limit }
        AgentPaneChat.maxBackgroundWait = .milliseconds(200)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let lead = try XCTUnwrap(rig.launcher.clients.last { $0.isAlive })
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let client = try XCTUnwrap(rig.launcher.clients.last { $0.isAlive })
        XCTAssertNil(ProjectDeletion.loss(ofThread: thread.projectKey))

        XCTAssertTrue(thread.deliver("[slow] start the server", from: nil))
        await soon(4) { thread.phase == .running }
        client.emitForTests(.background(tasks: 1, inTurn: true))
        await soon(3) { thread.backgroundTasks == 1 }
        client.endSlowTurn()
        await soon(8) { thread.phase == .ready }
        client.emitForTests(.background(tasks: 1, inTurn: false))
        await soon(4) { !thread.isWorkingInBackground }
        XCTAssertEqual(ProjectDeletion.loss(ofThread: thread.projectKey), .work, "overdue, but it still runs")

        XCTAssertNil(controller.coordinatorLoss(of: space.id))
        lead.emitForTests(.background(tasks: 1, inTurn: false))
        await soon(3) { coordinator.backgroundTasks == 1 }
        XCTAssertEqual(controller.coordinatorLoss(of: space.id), .work)
        let summary = await ProjectDeletion.summary(of: space.id)
        XCTAssertEqual(summary?.working, 1)
        XCTAssertEqual(summary?.coordinatorWorks, true)
    }

    /// A thread starts to work while the sheet is open: the person is asked again, with what is true now.
    func testWorkThatStartsWhileTheSheetIsOpenIsAskedAboutAgain() async throws {
        _ = paneRig()
        let (controller, _, space) = try deleteProjectRig("Late site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        XCTAssertTrue(coordinator.deliver("[slow] keep at it", from: nil))
        await soon(4) { coordinator.isAtWork }
        var shown: [ProjectDeletion.Summary] = []
        BrowserWindowController.testDeleteAnswer = { summary in
            shown.append(summary)
            guard shown.count == 1 else { return nil }
            XCTAssertTrue(thread.deliver("[slow] one more thing", from: nil))
            return true
        }
        controller.deleteProject(space.id)
        await soon(5) { shown.count == 2 }
        XCTAssertEqual(shown.map(\.working), [0, 1])
        XCTAssertNil(ProjectDeletion.pending[space.id], "nothing went on the old answer")
        XCTAssertTrue(thread.isAtWork)
    }

    /// A plain chat on the session a project's chat has: only the plain chat goes.
    func testDeletingAPlainChatLeavesAProjectsChatOnTheSameSession() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space) = try deleteProjectRig("Shared site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let session = try XCTUnwrap(coordinator.agentSessionID)
        XCTAssertTrue(coordinator.deliver("[slow] keep at it", from: nil))
        await soon(4) { coordinator.isAtWork }
        XCTAssertNil(AgentChatRemoval.work(kind: .claude, sessionID: session, open: nil), "the project's work isn't the plain chat's")
        ProjectDeletion.undoSeconds = 60
        let key = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: session, title: "Plan", profileID: nil, open: nil, in: controller))
        XCTAssertNotNil(ProjectSpaces.controller(of: coordinator), "the project keeps its chat")
        XCTAssertTrue(coordinator.isAtWork)
        AgentChatRemoval.finish(key, askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertNotNil(ProjectSpaces.controller(of: coordinator))
        XCTAssertTrue(coordinator.isAtWork)
        XCTAssertTrue(rig.launcher.deletedSessions.isEmpty)
        XCTAssertFalse(AgentDeletedChats.contains(session, kind: .claude))
    }

    /// News of a thread that comes during its Undo waits with it: its card, and its note for the coordinator.
    func testNewsOfAThreadBeingDeletedWaitsForTheUndo() async throws {
        let rig = paneRig()
        let (controller, _, space) = try deleteProjectRig("News site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let lead = try XCTUnwrap(rig.launcher.clients.last { $0.isAlive })
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = thread.projectKey, prompts = lead.prompts.count
        func cards() -> Int { coordinator.entries.count { if case .card(let card) = $0.kind { card.thread == key } else { false } } }
        let before = cards()
        ProjectDeletion.undoSeconds = 60
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "Done")
        XCTAssertTrue(ProjectDeletion.beginThread(key, in: controller.window))
        ProjectInbox.post(AgentPaneCard(kind: .ended(thread: key, from: "t1", text: "Late", how: "Finished")), in: space.id)
        XCTAssertEqual(cards(), 0)
        XCTAssertFalse(ProjectInbox.deliverNotes(space.id))
        XCTAssertEqual(lead.prompts.count, prompts, "the coordinator hears nothing about it")
        XCTAssertTrue(ProjectDeletion.undoThread(key))
        XCTAssertEqual(cards(), before + 1, "Undo brings the late one too")
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        await soon(4) { lead.prompts.count == prompts + 1 }
    }

    /// Another agent took over the coordinator: the sessions before it go when the project does.
    func testTheCoordinatorsEarlierSessionsGoWithTheProject() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space) = try deleteProjectRig("Switched site")
        let old = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let first = try XCTUnwrap(old.agentSessionID)
        controller.agentPaneController.switchAgent(of: old, to: rig.launcher.choiceList[0])
        await soon(8) { ProjectSpaces.coordinator(in: space.id).map { $0 !== old && $0.phase == .ready } ?? false }
        let next = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertTrue(next.send("Go on", context: [], contextNames: nil))
        await soon(8) { !next.isTakingOver && !next.isBusy }
        ProjectCoordinator.saveNow(next)
        XCTAssertEqual(ProjectChatStore.record(next.projectKey)?.earlierSessions, [.init(kind: .claude, id: first)])
        let second = try XCTUnwrap(next.agentSessionID)
        let found = await ProjectDeletion.summary(of: space.id)
        ProjectDeletion.undoSeconds = 60
        XCTAssertTrue(ProjectDeletion.begin(try XCTUnwrap(found), keepCopies: true, in: controller.window))
        ProjectDeletion.finish(space.id)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(Set(rig.launcher.deletedSessions), [first, second])
    }

    /// Undo of "Start a New Coordinator Chat" keeps what was typed and added in the new one.
    func testUndoOfANewCoordinatorChatKeepsWhatWasTypedInIt() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window, space) = try deleteProjectRig("Typed site")
        let old = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let key = old.projectKey
        ProjectCoordinator.saveNow(old)
        ProjectDeletion.undoSeconds = 60
        controller.startNewCoordinatorChat(in: space.id)
        await soon(8) { ProjectSpaces.coordinator(in: space.id).map { $0.projectKey != key && $0.phase == .ready } ?? false }
        let box = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        let pane = try paneView(controller)
        pane.composer.string = "Not sent yet"
        _ = try box.attachments.add(data: Data("a".utf8), name: "notes.txt", mimeType: "text/plain")
        try XCTUnwrap(controller.undoToasts.last).onUndo?()
        await soon(8) { ProjectSpaces.coordinator(in: space.id)?.projectKey == key }
        let back = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertEqual(try paneView(controller).composer.string, "Not sent yet")
        XCTAssertEqual(back.attachments.pending.map(\.name), ["notes.txt"])
        _ = window
    }
}
