@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Agent experience PR B) Deleting a project or a thread: the sheet's counts, the 8 s Undo with nothing removed meanwhile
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
        let (controller, window, space) = try deleteProjectRig("Delete site")
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Write the FAQ")
        ProjectSpaces.setMuted(space.id, true)

        // The project menu ends with Delete Project…; the sheet's counts are exact.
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
        XCTAssertEqual(sheet.keepLines.map(\.stringValue), ProjectDeletion.Summary.keeps)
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
        let (controller, _, space) = try deleteProjectRig("Final site")
        _ = try await paneCoordinator(controller, space.id)
        _ = try await deleteTestThread(controller, space.id, task: "Check the links")
        ProjectSpaces.setMuted(space.id, true)
        ProjectDeletion.undoSeconds = 2
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        await soon(4) { !ProjectDeletion.pending.isEmpty }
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
        _ = rig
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

    func testDeletingAThreadAsksInPlaceAndCanBeUndone() async throws {
        let rig = paneRig()
        let (controller, window, space) = try deleteProjectRig("Thread site")
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await deleteTestThread(controller, space.id, task: "Fix the export")
        let key = thread.projectKey
        controller.refreshProjectDesk()
        let panel = controller.projectDesk.threadsPanel
        XCTAssertEqual(panel.shownRows.count, 1)

        let menu = try XCTUnwrap(controller.threadRowMenu(.live(key)))
        XCTAssertEqual(menu.items.last?.title, "Delete Thread…")
        // Cancel in the confirm: nothing happens.
        ProjectDeletion.undoSeconds = 60
        BrowserWindowController.testThreadDeleteAnswer = false
        BrowserWindowController.lastThreadDeleteConfirm = nil
        controller.deleteThread(key, anchor: nil)
        await soon(4) { BrowserWindowController.lastThreadDeleteConfirm != nil }
        XCTAssertEqual(BrowserWindowController.lastThreadDeleteConfirm?.questionLabel.stringValue, "Delete t1? Its chat goes; its artifacts stay.")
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

        // Final: its saved chat goes; the project stays.
        ProjectDeletion.undoSeconds = 0.2
        controller.deleteThread(key, anchor: nil)
        await soon(4) { ProjectChatStore.record(key) == nil }
        XCTAssertTrue(ProjectDeletion.pendingThreads.isEmpty)
        XCTAssertNil(ProjectChatStore.record(key))
        XCTAssertNotNil(AereProjects.project(space.id))
        controller.refreshProjectDesk()
        XCTAssertTrue(panel.shownRows.isEmpty)
        _ = rig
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
        let toasts = controller.rootView.subviews.compactMap { $0 as? ProjectDeletedToastView }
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

    /// (Review M3) A thread's uncommitted work isn't left behind unsaid: the confirm says it is kept, and it moves. With
    /// nothing uncommitted the copy goes, as when any chat closes, but only once the Undo is over.
    func testDeletingAThreadKeepsItsUncommittedWork() async throws {
        let rig = paneRig()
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
        XCTAssertEqual(BrowserWindowController.lastThreadDeleteConfirm?.questionLabel.stringValue,
                       "Delete t1? Its chat goes; its artifacts stay. Its uncommitted file is kept in ~/.aere/kept.")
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

        let confirm = ProjectThreadDeleteConfirm(question: "Delete t3? Its chat goes; its artifacts stay.")
        window.contentView = confirm.view
        window.setContentSize(NSSize(width: 300, height: 92))
        await paneSnapshot(window, "thread-delete-confirm-light")
        let long = ProjectThreadDeleteConfirm(question: ProjectDeletion.threadQuestion("t3", files: 4))
        XCTAssertGreaterThan(long.questionLabel.frame.height, confirm.questionLabel.frame.height, "a second line has room")
        XCTAssertGreaterThan(long.deleteButton.frame.minY, long.questionLabel.frame.maxY)
        XCTAssertLessThanOrEqual(long.deleteButton.frame.maxY, long.view.frame.height)
        window.setContentSize(long.view.frame.size)
        window.contentView = long.view
        await paneSnapshot(window, "thread-delete-confirm-files-light")
    }
}
