@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Agent experience PR B) Deleting a project or a thread: the sheet's counts, the 8 s Undo with nothing removed meanwhile
/// (a crash then deletes nothing), the final delete (store, saved chats, keys, copies) at the timer, at window close and
/// at quit, the menus and the Command Bar. design.md "Deleting a project", mockups 10 and 11.
extension AgentPaneE2ETests {
    private func deleteProjectRig(_ name: String) throws -> (BrowserWindowController, NSWindow, Space) {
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
        paneMakeProject(controller, space.id, folder: try makePlainFolder(name), name: name)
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
        _ = await waitUntil(timeout: 8) { !ProjectSpaces.threads(in: spaceID).isEmpty }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: spaceID).last)
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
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
        _ = await waitUntil(timeout: 4) { asked != nil }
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
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        _ = await waitUntil(timeout: 4) { AereProjects.project(space.id) == nil }
        XCTAssertNil(AereProjects.project(space.id))
        XCTAssertFalse(AereProjects.list(profileID: space.profileID).contains { $0.id == space.id })
        XCTAssertNil(controller.openProject, "the page goes back to plain chats")
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty, "its threads stop")
        XCTAssertEqual(thread.phase, .closed)
        let toast = try XCTUnwrap(BrowserWindowController.projectDeletedToast)
        XCTAssertEqual(toast.message, "Deleted Delete site")
        XCTAssertNotNil(driver.findView(identifier: "aere.projectDelete.undo", in: window))
        XCTAssertEqual(toast.undoTitle, "Undo · 8")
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
        ProjectDeletion.undoSeconds = 0.3
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        _ = await waitUntil(timeout: 4) { !ProjectDeletion.pending.isEmpty }
        XCTAssertNotNil(BrowserWindowController.projectDeletedToast)
        _ = await waitUntil(timeout: 4) { ProjectDeletion.pending.isEmpty }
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
        // Undo after the end does nothing.
        XCTAssertFalse(ProjectDeletion.undo(space.id))
        _ = rig
    }

    func testACrashDuringTheUndoDeletesNothing() async throws {
        let rig = paneRig()
        let (controller, _, space) = try deleteProjectRig("Crash site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        ProjectCoordinator.saveNow(coordinator)
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        _ = await waitUntil(timeout: 4) { !ProjectDeletion.pending.isEmpty }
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
        _ = try await paneCoordinator(controller, space.id)
        BrowserWindowController.testDeleteAnswer = { _ in true }
        controller.deleteProject(space.id)
        _ = await waitUntil(timeout: 4) { !ProjectDeletion.pending.isEmpty }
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
        _ = await waitUntil(timeout: 4) { !ProjectDeletion.pending.isEmpty }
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
        BrowserWindowController.testThreadDeleteAnswer = false
        controller.deleteThread(key, anchor: nil)
        XCTAssertEqual(BrowserWindowController.lastThreadDeleteConfirm?.questionLabel.stringValue, "Delete t1? Its chat goes; its artifacts stay.")
        XCTAssertTrue(ProjectDeletion.pendingThreads.isEmpty)
        XCTAssertEqual(panel.shownRows.count, 1)

        BrowserWindowController.testThreadDeleteAnswer = true
        controller.deleteThread(key, anchor: nil)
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
        _ = await waitUntil(timeout: 4) { ProjectDeletion.pendingThreads.isEmpty }
        XCTAssertNil(ProjectChatStore.record(key))
        XCTAssertNotNil(AereProjects.project(space.id))
        controller.refreshProjectDesk()
        XCTAssertTrue(panel.shownRows.isEmpty)
        _ = rig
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
    }
}
