@testable import Aere_Browser
import AppKit
import XCTest

/// (Managing things, part 5) The Agents side's rows are handled as the sidebar's are: right-click menus in the standard order,
/// ⌫ and Return, Undo; ⌘W closes what is in front inside a project first.
extension AgentPaneE2ETests {
    private func manageProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space) {
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectDeletion.resetForTests()
                ArtifactDeletion.resetForTests()
                BrowserWindowController.testThreadDeleteAnswer = nil
                ProjectSpaces.resetForTests()
            }
        }
        paneUseProjectChatFolder()
        ItemUndo.seconds = 60
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: try makePlainFolder(name), name: name)
        ProjectSides.set(.agents, for: space.id)
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(space.id) != nil { paneRemoveProject(controller, space.id) } } }
        return (controller, window, space)
    }

    private func startedThread(_ controller: BrowserWindowController, _ spaceID: UUID, _ task: String) async throws -> AgentPaneChat {
        let before = ProjectSpaces.threads(in: spaceID).count
        controller.startThreadFromPanel(.claude, task: task)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: spaceID).count == before + 1 }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: spaceID).last)
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        controller.refreshProjectDesk()
        return thread
    }

    private func artifact(in space: Space, _ title: String) async throws -> AereArtifact {
        let maker = ArtifactMaker(profileID: space.profileID, projectID: space.id, chatKey: UUID(), label: "t1", agent: "claude")
        return try await AereArtifacts.create(title: title, kind: .page, summary: "",
                                              payload: ArtifactFiles.payload(content: "<h1>\(title)</h1>", kind: .page), by: maker)
    }

    /// ⌘W inside a project: the artifact beside the chat, then the thread, then the project.
    func testCommandWClosesTheArtifactThenTheThreadThenTheProject() async throws {
        _ = paneRig()
        let (controller, window, space) = try manageProject("Close order")
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await startedThread(controller, space.id, "Fix the export")
        let page = try await artifact(in: space, "Pricing page")
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertTrue(controller.projectPageThread === thread)
        controller.openArtifact(page.id)
        XCTAssertNotNil(controller.artifactViewer)

        func commandW() { XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)) }
        commandW()
        XCTAssertNil(controller.artifactViewer, "the artifact first")
        XCTAssertTrue(controller.projectPageThread === thread, "the thread is still open")
        commandW()
        XCTAssertNil(controller.projectPageThread, "then the thread")
        XCTAssertNotEqual(thread.phase, .closed, "its agent goes on")
        XCTAssertEqual(controller.openProject?.id, space.id, "the project's page")
        commandW()
        XCTAssertNil(controller.openProject, "then the project")
    }

    /// ↓ in the search field, then Return, ⌫ and Undo on the threads and artifacts of the list.
    func testTheThreadsListTakesTheSidebarsKeys() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window, space) = try manageProject("Keys site")
        _ = try await paneCoordinator(controller, space.id)
        _ = try await startedThread(controller, space.id, "Fix the export")
        let newest = try await startedThread(controller, space.id, "Check the links")
        let page = try await artifact(in: space, "Pricing page")
        controller.refreshProjectDesk()
        let panel = controller.projectDesk.threadsPanel, keyboard = panel.keyboard
        window.layoutIfNeeded()
        XCTAssertFalse(keyboard.isFocused, "AppKit never picks it by itself")

        window.makeFirstResponder(panel.searchBox.field)
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        XCTAssertTrue(keyboard.isFocused)
        XCTAssertEqual(keyboard.target, .artifact(page.id), "the shelf is above the threads")
        XCTAssertEqual((keyboard.mark.superview as? ArtifactCardView)?.item?.id, page.id)
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertNil(AereArtifacts.artifact(page.id), "⌫ deletes it at once")
        controller.undoToasts.last?.onUndo?()
        XCTAssertNotNil(AereArtifacts.artifact(page.id))

        controller.refreshProjectDesk()
        let first = try XCTUnwrap(panel.shownRows.first)
        while keyboard.target != .thread(first.id), keyboard.isFocused, keyboard.target != nil {
            let before = keyboard.target
            driver.pressKey("\u{F701}", keyCode: 125, in: window)
            if keyboard.target == before { break }
        }
        XCTAssertEqual(keyboard.target, .thread(first.id))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        _ = await waitUntil(timeout: 4) { ProjectDeletion.isHidden(thread: first.id.key) }
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.shownRows.count, 1)
        XCTAssertEqual(keyboard.target, panel.shownRows.first.map { .thread($0.id) }, "the line goes to the one that took its place")
        controller.undoToasts.last?.onUndo?()
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.shownRows.count, 2)

        // Return: the thread opens with its name in its header being typed over.
        driver.pressKey("\r", keyCode: 36, in: window)
        XCTAssertNotNil(controller.projectPageThread)
        XCTAssertTrue(panel.threadBar.isRenaming)
        _ = newest
    }

    /// Folders and "without asking" rules: ⌫ or their menu takes one away, Undo puts it back where it was.
    func testRemovingAFolderOrARuleCanBeUndone() async throws {
        _ = paneRig()
        let (controller, window, space) = try manageProject("Context rows")
        let more = try makePlainFolder("context-more")
        AereProjects.edit(space.id) { $0.folders.append(self.paneFolder(more)) }
        let folders = try XCTUnwrap(AereProjects.project(space.id)).folders.map(\.path)
        ProjectCoordinator.allow("read", in: space.id)
        ProjectCoordinator.allow("edit", in: space.id)
        _ = try await paneCoordinator(controller, space.id)
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let context = controller.projectDesk.threadsPanel.context
        XCTAssertEqual(context.folderRows.count, 2)

        XCTAssertTrue(window.makeFirstResponder(context.folderRows[0]))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertEqual(AereProjects.project(space.id)?.folders.map(\.path), [folders[1]])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folders[0]), "the folder itself stays")
        XCTAssertEqual(controller.undoToasts.last?.message, "Removed \(URL(fileURLWithPath: folders[0]).lastPathComponent) from the project")
        controller.undoToasts.last?.onUndo?()
        XCTAssertEqual(AereProjects.project(space.id)?.folders.map(\.path), folders, "back in its place")

        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        // (Under the tools, skills and folders: scrolled to, as a person does.)
        context.allowedRows[0].scrollToVisible(context.allowedRows[0].bounds)
        let menu = try rightClickMenu(on: context.allowedRows[0])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [])
        try press("aere.menu.allowed.revoke", in: menu)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space.id), ["edit"], "its agents ask again at once")
        controller.undoToasts.last?.onUndo?()
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space.id), ["read", "edit"])
    }

    /// One thread menu: the same from the list and from the ⋯ of the open thread, in the standard order.
    func testTheOneThreadMenuIsInTheStandardOrder() async throws {
        _ = paneRig()
        let (controller, _, space) = try manageProject("Menu site")
        _ = try await paneCoordinator(controller, space.id)
        let thread = try await startedThread(controller, space.id, "Fix the export")
        let id = ProjectThreadsModel.RowID.live(thread.projectKey)
        let closed = try XCTUnwrap(controller.threadRowMenu(id))
        XCTAssertEqual(ItemMenuRule.problems(in: closed, needs: [.open, .rename, .delete]), [])
        XCTAssertNil(closed.item(withIdentifier: "aere.menu.thread.close"))
        controller.openProjectThread(ObjectIdentifier(thread))
        let open = try XCTUnwrap(controller.threadRowMenu(id))
        XCTAssertEqual(ItemMenuRule.problems(in: open, needs: [.open, .rename, .close, .delete]), [])
        XCTAssertNotNil(open.item(withIdentifier: "aere.menu.handTo"))
        try press("aere.menu.thread.close", in: open)
        XCTAssertNil(controller.projectPageThread)
        XCTAssertNotEqual(thread.phase, .closed)
    }
}
