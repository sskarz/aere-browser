@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agents redesign PR 3, 2026-12-14) Projects are labels, not Spaces: the New project sheet (a name only, two
/// folders, a picture), the ··· menu (rename, folders, coordinator, finished threads, archive), project Spaces moved
/// over once, a thread of a two-folder project working in a workbench (a copy and a link), the other folders going only
/// to agents that take them, the sweep tidying workbenches, and the Agents side in every Space (⌘J too).
///
/// Snapshots: `agents-redesign-pr3-*-{light,dark}.png` (copied to docs/screenshots/agents-redesign/pr3/).
extension AgentPaneE2ETests {
    private func projectsCleanup(_ controller: BrowserWindowController) -> (UUID) -> Void {
        var made: [UUID] = []
        let original = controller.currentSpace.id
        let before = Set(controller.workspace.spaces.map(\.id))
        addTeardownBlock {
            MainActor.assumeIsolated {
                made.forEach { paneRemoveProject(controller, $0) }
                BrowserWindowController.testNewProjectAnswer = nil
                ProjectSheetController.testFolderPanelResult = nil
                AereProjects.resetForTests()
                ProjectSpaces.resetForTests()
                controller.switchToSpace(original)
                for space in controller.workspace.spaces where !before.contains(space.id) {
                    try? controller.workspace.deleteSpace(space.id)
                }
            }
        }
        return { made.append($0) }
    }

    private func useTemporaryCopiesFolder() -> URL {
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        let scratch = copies.deletingLastPathComponent().appendingPathComponent(copies.lastPathComponent + "-scratch", isDirectory: true)
        AereProjects.scratchRootOverride = scratch
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
            try? FileManager.default.removeItem(at: scratch)
        }
        return copies
    }

    // MARK: New project sheet

    func testANewProjectNeedsOnlyANameAndGetsAScratchFolder() async throws {
        let rig = paneRig()
        _ = useTemporaryCopiesFolder()
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)

        let sheet = ProjectSheetController(mode: .new, coordinator: .claude)
        let view = sheet.content
        XCTAssertFalse(view.createButton.isEnabled,
                       "no name yet: Create project waits")
        XCTAssertEqual(view.stampButtons.count, 12)
        XCTAssertEqual(view.colorButtons.count, 6)
        view.setName("Errands")
        XCTAssertTrue(view.createButton.isEnabled, "a name is all it needs")
        view.pick(shape: .rocket)
        view.pick(color: .blue)
        XCTAssertEqual(view.value.icon, .stamp(.rocket, .blue))
        XCTAssertEqual(view.value.folders, [])
        XCTAssertEqual(view.value.coordinator, .claude)
        await sheetSnapshot(view, "agents-redesign-pr3-new-project-light")
        await sheetSnapshot(view, "agents-redesign-pr3-new-project-dark")

        let project = controller.createProject(view.value)
        remember(project.id)
        XCTAssertEqual(controller.openProjectID, project.id)
        XCTAssertEqual(controller.projectSide, .agents)
        XCTAssertEqual(project.folders, [])
        // Its threads work in an empty scratch folder of their own.
        let scratch = try XCTUnwrap(AereProjects.scratchFolder(for: project))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertEqual(chat.projectSpaceID, project.id)
        XCTAssertEqual(chat.workplace, .sameFolder(scratch))
        XCTAssertEqual(rig.launcher.folders.last, .some(scratch))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path), [])
    }

    func testANewProjectWithTwoFoldersAndAPicture() async throws {
        _ = paneRig()
        let git = try makeGitProject("shop")
        let plain = try makePlainFolder("notes")
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)

        // Opened with a folder dropped on the sidebar: its name is the folder's; + Add folder adds the other.
        let sheet = ProjectSheetController(mode: .new, folders: [git], coordinator: .codex)
        let view = sheet.content
        XCTAssertEqual(view.value.name, "shop")
        ProjectSheetController.testFolderPanelResult = [plain]
        view.addFolderButton.performClick(nil)
        XCTAssertEqual(view.folderRows.count, 2)
        // Git folders default to each thread its own copy; plain folders work right in them.
        _ = await waitUntil(timeout: 10) { view.value.folders.first?.isGit == true }
        XCTAssertEqual(view.value.folders.map(\.mode), [.ownCopy, .inPlace])
        // (PR A) The own-copy choice is in each row's ··· menu.
        XCTAssertEqual(view.folderRows[0].menu().items.map(\.title).filter { !$0.isEmpty }, ["Own copy per thread", "Work right in it", "Remove"])
        XCTAssertEqual(view.folderRows[1].menu().items.map(\.title), ["Remove"])
        view.setMode(.ownCopy, at: 1)
        XCTAssertEqual(view.value.folders[1].mode, .inPlace, "a plain folder can't be copied")
        view.setMode(.inPlace, at: 0)
        XCTAssertEqual(view.value.folders[0].mode, .inPlace)
        view.setMode(.ownCopy, at: 0)

        // Any picture dropped in becomes the icon (a small PNG).
        let picture = NSImage(size: NSSize(width: 400, height: 300), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 80, dy: 60)).fill()
            return true
        }
        view.pictureWell.take(picture)
        guard case .picture(let data) = view.value.icon else { return XCTFail("the picture is the icon") }
        let stored = try XCTUnwrap(NSImage(data: data))
        XCTAssertLessThanOrEqual(max(stored.size.width, stored.size.height), 128)
        await sheetSnapshot(view, "agents-redesign-pr3-new-project-folders-light")
        await sheetSnapshot(view, "agents-redesign-pr3-new-project-folders-dark")

        let project = controller.createProject(view.value)
        remember(project.id)
        XCTAssertEqual(project.folders.count, 2)
        XCTAssertEqual(project.coordinator, .codex)
        // Saved with its picture (schema v31) and read back the same.
        let store = try XCTUnwrap(controller.workspace.store)
        let records = await store.projects()
        let record = try XCTUnwrap(records.first { $0.id == project.id })
        let read = AereProject(record: record)
        XCTAssertEqual(read.name, project.name)
        XCTAssertEqual(read.icon, project.icon)
        XCTAssertEqual(read.folders, project.folders)
        XCTAssertEqual(read.coordinator, project.coordinator)
        window.layoutIfNeeded()
        XCTAssertEqual(controller.rootView.sidebar.projectSection.model?.folderLine, project.folderLine)
        XCTAssertTrue(project.folderLine.contains("2 folders"), project.folderLine)
    }

    /// (Nightly review B4) A git check that fails (here: no git) never turns a folder set to own copies into one worked
    /// in place; a new folder's Create waits for its check.
    func testTheSheetsGitCheckOnlyEverUpgradesAFolder() async throws {
        let git = try makeGitProject("sheet-app")
        AgentWorktrees.pretendNoGit = true
        addTeardownBlock { AgentWorktrees.pretendNoGit = false }
        let project = AereProject(profileID: UUID(), name: "Sheet app", icon: .stamp(.book, .blue),
                                  folders: [AereProject.Folder(path: git.path, mode: .ownCopy, isGit: true)], coordinator: nil)
        let edit = ProjectSheetController(mode: .edit(project), focus: .name)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(edit.content.value.folders, project.folders, "the stored mode stays when the check can't answer")
        XCTAssertTrue(edit.content.createButton.isEnabled, "Save doesn't wait for the check of a folder it already had")

        let new = ProjectSheetController(mode: .new, folders: [git])
        XCTAssertFalse(new.content.createButton.isEnabled, "Create waits for the folder's check")
        let answered = await waitUntil(timeout: 10) { new.content.gitChecksPending.isEmpty }
        XCTAssertTrue(answered)
        XCTAssertTrue(new.content.createButton.isEnabled)
    }

    /// The sheet drawn alone (it is a sheet on the window in the app).
    private func sheetSnapshot(_ view: ProjectSheetView, _ name: String) async {
        let host = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize(width: 520)), styleMask: [.borderless],
                            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentView = view
        host.appearance = NSAppearance(named: name.hasSuffix("-dark") ? .darkAqua : .aqua)
        host.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(150))
        saveSnapshot(of: view, name)
        host.contentView = nil
    }

    // MARK: The ··· menu

    func testTheProjectMenuRenamesChangesFoldersAndArchives() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("menu-site")
        let other = try makePlainFolder("menu-docs")
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        let project = controller.createProject(ProjectSheetResult(name: "Menu site", icon: .stamp(.flag, .red),
                                                                  folders: [paneFolder(folder)], coordinator: .claude))
        remember(project.id)
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertEqual(section.openProjectRow?.title, "Menu site")
        XCTAssertNotNil(section.openProjectRow?.moreButton, "the open project has its ··· button")

        // The standard order (docs/design/managing-things.md): Open, its own actions, Rename…, Delete….
        // (Review 5) Close Project only while the project's page shows.
        let menu = try XCTUnwrap(controller.projectMenu(project.id))
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["Open Project", "Start a New Coordinator Chat", "Project Settings…", "Change Icon…", "Folders…", "Mute Notifications", "Archive", "Rename…"]
                       + (controller.showsProjectPage ? ["Close Project"] : []) + ["Delete Project…"])
        await paneSnapshot(window, "agents-redesign-pr3-project-page-light")
        await paneSnapshot(window, "agents-redesign-pr3-project-page-dark")

        // Rename…: the header's name becomes a field; Return keeps it.
        _ = try await paneCoordinator(controller, project.id)
        controller.refreshProjectDesk()
        menu.performActionForItem(at: menu.index(of: try XCTUnwrap(menu.item(withIdentifier: "aere.menu.project.rename"))))
        let header = controller.projectDesk.header
        XCTAssertTrue(header.isRenaming)
        header.renameField.stringValue = "Menu site 2"
        header.endRename(commit: true)
        XCTAssertEqual(AereProjects.project(project.id)?.name, "Menu site 2")
        XCTAssertFalse(header.isRenaming)

        // Change Icon…: the icon popover.
        menu.performActionForItem(at: menu.index(of: try XCTUnwrap(menu.item(withIdentifier: "aere.menu.project.icon"))))
        let picker = try XCTUnwrap(BrowserWindowController.lastIconPicker)
        picker.view.pick(shape: .moon)
        picker.view.pick(color: .plum)
        XCTAssertEqual(AereProjects.project(project.id)?.icon, .stamp(.moon, .plum))

        // Folders…: the project's settings, where folders are added.
        menu.performActionForItem(at: menu.index(of: try XCTUnwrap(menu.item(withIdentifier: "aere.menu.project.folders"))))
        let settings = try XCTUnwrap(controller.projectSettingsCard)
        XCTAssertEqual(settings.section, .folders)
        BrowserWindowController.testPickedFolders = { [other] }
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testPickedFolders = nil } }
        settings.addFolderButton.performClick(nil)
        _ = await waitUntil(timeout: 5) { AereProjects.project(project.id)?.folders.count == 2 }
        XCTAssertEqual(AereProjects.project(project.id)?.folders.count, 2)
        controller.dismissOverlay()

        // Archive: the page stays, readable, with "Archived · Unarchive"; it leaves the list; Archived brings it back.
        let again = try XCTUnwrap(controller.projectMenu(project.id))
        again.performActionForItem(at: again.index(of: try XCTUnwrap(again.item(withIdentifier: "aere.menu.project.archive"))))
        _ = await waitUntil(timeout: 2) { section.model?.archivedCount == 1 }
        XCTAssertEqual(controller.openProjectID, project.id, "the page on screen stays")
        XCTAssertFalse(controller.projectDesk.archivedStrip.isHidden)
        XCTAssertNotNil(controller.projectMenu(project.id)?.item(withIdentifier: "aere.menu.project.unarchive"))
        XCTAssertFalse(section.model?.projects.contains { $0.id == project.id } ?? true)
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.archived", in: window))
        let archived = controller.archivedProjectsMenu()
        let back = try XCTUnwrap(archived.item(withIdentifier: "aere.menu.project.unarchive.\(project.id.uuidString)"))
        archived.performActionForItem(at: archived.index(of: back))
        XCTAssertEqual(controller.openProjectID, project.id)
        XCTAssertEqual(AereProjects.project(project.id)?.isArchived, false)
        _ = other
    }

    // MARK: Moving project Spaces over

    func testProjectSpacesMoveOverOnce() async throws {
        _ = paneRig()
        let folder = try makeGitProject("moved-shop")
        let (controller, _) = try paneWindow()
        _ = projectsCleanup(controller)
        let store = try XCTUnwrap(controller.workspace.store)
        let space = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Shop"), theme: .blue,
                                                         profileID: controller.currentSpace.profileID)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        ProjectSpaces.setMuted(space.id, true)
        store.setSpaceProjectFolder(spaceID: space.id, path: folder.path)
        let saved = await store.spaceProjectFolders()
        XCTAssertEqual(saved[space.id], folder.path)

        await AereProjects.migrate(controller.workspace)
        let project = try XCTUnwrap(AereProjects.project(space.id), "the project keeps the Space's id")
        XCTAssertEqual(project.name, space.name)
        XCTAssertEqual(project.folders, [AereProject.Folder(path: folder.path, mode: .ownCopy, isGit: true)])
        XCTAssertEqual(project.icon, .stamp(.star, .blue), "a stamp in the Space's colour")
        XCTAssertEqual(AereProjects.openProject(in: space.id), space.id, "its Space opens on it")
        XCTAssertTrue(ProjectSpaces.isMuted(project.id), "muting carries over")
        XCTAssertNotNil(controller.workspace.space(space.id), "the Space stays an ordinary Space")
        let left = await store.spaceProjectFolders()
        XCTAssertNil(left[space.id], "moved over: the Space's folder is cleared")
        let records = await store.projects()
        XCTAssertTrue(records.contains { $0.id == space.id })

        // Again (an old folder left behind): no second project, nothing changed.
        AereProjects.edit(space.id) { $0.name = "Renamed since" }
        store.setSpaceProjectFolder(spaceID: space.id, path: folder.path)
        await AereProjects.migrate(controller.workspace)
        XCTAssertEqual(AereProjects.project(space.id)?.name, "Renamed since")
        XCTAssertEqual(AereProjects.list(profileID: space.profileID).filter { $0.id == space.id }.count, 1)
        let cleared = await store.spaceProjectFolders()
        XCTAssertNil(cleared[space.id])
    }

    /// (Nightly review B7) A project Space whose threads worked right in its folder ("In this folder" picked last) moves
    /// over with its git folder in place, not as own copies.
    func testAProjectSpaceThatWorkedInItsFolderKeepsThatMode() async throws {
        _ = paneRig()
        let folder = try makeGitProject("moved-in-place")
        let (controller, _) = try paneWindow()
        _ = projectsCleanup(controller)
        let store = try XCTUnwrap(controller.workspace.store)
        let oldMode = AereSettings.shared.defaults.string(forKey: AgentWorkplaceMemory.modeKey)
        addTeardownBlock {
            MainActor.assumeIsolated { AereSettings.shared.defaults.set(oldMode, forKey: AgentWorkplaceMemory.modeKey) }
        }
        AereSettings.shared.defaults.set(AgentChatWorkplace.Mode.sameFolder.rawValue, forKey: AgentWorkplaceMemory.modeKey)
        let space = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("In place"), theme: .green,
                                                         profileID: controller.currentSpace.profileID)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        store.setSpaceProjectFolder(spaceID: space.id, path: folder.path)
        await AereProjects.migrate(controller.workspace)
        let project = try XCTUnwrap(AereProjects.project(space.id))
        XCTAssertEqual(project.folders, [AereProject.Folder(path: folder.path, mode: .inPlace, isGit: true)],
                       "the mode the Space used is kept")
    }

    // MARK: Several folders

    func testAThreadOfATwoFolderProjectWorksInAWorkbench() async throws {
        let rig = paneRig()
        let copies = useTemporaryCopiesFolder()
        let git = try makeGitProject("bench-app")
        let plain = try makePlainFolder("bench-notes")
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        let project = controller.createProject(ProjectSheetResult(name: "Bench", icon: .stamp(.pencil, .ochre),
                                                                  folders: [paneFolder(git), paneFolder(plain)], coordinator: nil))
        remember(project.id)
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertEqual(chat.workplace.mode, .workbench)
        let bench = try XCTUnwrap(chat.workplace.workbench)
        XCTAssertTrue(bench.path.hasPrefix(copies.appendingPathComponent("workbench").path), bench.path)
        XCTAssertEqual(rig.launcher.folders.last, .some(bench), "the thread works in its workbench")
        let parts = try XCTUnwrap(chat.workplace.parts)
        XCTAssertEqual(parts.count, 2)
        let copy = try XCTUnwrap(parts[0].entry)
        let link = try XCTUnwrap(parts[1].entry)
        XCTAssertTrue(parts[0].ownCopy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent(".git").path), "a worktree of the git folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("README.md").path)
            || ((try? FileManager.default.contentsOfDirectory(atPath: copy.path))?.count ?? 0) > 1)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), plain.path, "a link to the plain folder")
        XCTAssertEqual(Set(chat.workplace.realFolders.map(\.path)), [copy.path, plain.path])
        try await paneSend("Tidy the export notes", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.model?.threads.count == 1 }
        XCTAssertEqual(controller.rootView.sidebar.projectSection.model?.threads.first?.line, "2 folders")
        await paneSnapshot(window, "agents-redesign-pr3-agents-side-light")
        await paneSnapshot(window, "agents-redesign-pr3-agents-side-dark")

        // After a relaunch it works there as before: the agent is told the same folders again.
        _ = await waitUntil(timeout: 5) { ProjectChatStore.record(chat.projectKey)?.realFolders != nil }
        let saved = try XCTUnwrap(ProjectChatStore.record(chat.projectKey))
        let read = try JSONDecoder().decode(ProjectChatRecord.self, from: JSONEncoder().encode(saved))
        let again = AgentPaneController.workplace(ofThread: read)
        XCTAssertEqual(again.workingFolder?.path, bench.path)
        XCTAssertEqual(again.realFolders.map(\.path), chat.workplace.realFolders.map(\.path))
        XCTAssertEqual(again.mode, .sameFolder, "closing it takes nothing away")

        // A link in the place of a copy isn't the copy.
        XCTAssertEqual(again.foldersToTell.map(\.path), again.realFolders.map(\.path))
        let aside = bench.appendingPathComponent("aside", isDirectory: true)
        try FileManager.default.moveItem(at: copy, to: aside)
        try FileManager.default.createSymbolicLink(at: copy, withDestinationURL: plain.deletingLastPathComponent())
        XCTAssertEqual(again.foldersToTell.map(\.path), [plain.path])
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.moveItem(at: aside, to: copy)

        // Closing the thread tidies its workbench (the plain folder stays).
        AgentPaneController.testCopyAnswer = true
        controller.agentPaneController.closeChat(chat, ask: true)
        _ = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: bench.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plain.path))
        // (PR 551) A saved workbench layout lets a reopened thread remake its removed workbench at the original path;
        // legacy records without workbenchLayout return .none with no realFolders.
        let rebuilt = AgentPaneController.workplace(ofThread: read)
        XCTAssertEqual(rebuilt.mode, .workbench)
        XCTAssertEqual(rebuilt.remakeWorkbenchAt?.standardizedFileURL, bench.standardizedFileURL)
        XCTAssertTrue(rebuilt.needsWorkbench)
        XCTAssertEqual(rebuilt.parts?.map(\.ownCopy), [true, false])
        XCTAssertNil(rebuilt.parts?.first?.entry, "the git copy is gone until remade")
        var legacy = read
        legacy.workbenchLayout = nil
        XCTAssertEqual(AgentPaneController.workplace(ofThread: legacy).realFolders, [], "it is gone")
    }

    func testTheSweepRemovesWorkbenchesLeftBehind() async throws {
        _ = useTemporaryCopiesFolder()
        let git = try makeGitProject("left-app")
        let plain = try makePlainFolder("left-notes")
        try "keep me\n".write(to: plain.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let place = AgentChatWorkplace.workbench([.init(folder: git, ownCopy: true), .init(folder: plain, ownCopy: false)],
                                                 project: "Left behind")
        let made = try await AgentWorkbench.make(place, agent: "claude")
        let bench = try XCTUnwrap(made.workbench)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bench.path))

        let result = await AgentWorktrees.sweepLeftoverCopies()
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.path), "the workbench is gone")
        XCTAssertTrue(result.removed.contains { $0.lastPathComponent == bench.lastPathComponent }, "\(result.removed)")
        XCTAssertEqual(try String(contentsOf: plain.appendingPathComponent("notes.txt"), encoding: .utf8), "keep me\n",
                       "only the link went, never the folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentWorkbench.root.appendingPathComponent("left-behind").path),
                       "an empty project folder goes too")
    }

    /// (Review) A workbench of own copies only: removing the last copy took the empty workbench with it, which used to
    /// read as "kept, it has changes".
    func testAWorkbenchOfCopiesOnlyIsRemovedCleanly() async throws {
        _ = useTemporaryCopiesFolder()
        let one = try makeGitProject("only-one")
        let two = try makeGitProject("only-two")
        let place = AgentChatWorkplace.workbench([.init(folder: one, ownCopy: true), .init(folder: two, ownCopy: true)],
                                                 project: "Copies only")
        let made = try await AgentWorkbench.make(place, agent: "codex")
        let bench = try XCTUnwrap(made.workbench)
        XCTAssertEqual(made.parts?.allSatisfy(\.ownCopy), true)
        let removal = try await AgentWorkbench.remove(made, discardChanges: false)
        XCTAssertTrue(removal.removed)
        XCTAssertEqual(removal.keptCopies, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.deletingLastPathComponent().path), "the project's folder goes too")
    }

    /// (Nightly review B1) Folders… changing a one-folder project's copy mode reaches the page already open: the new
    /// chat box starts again in the new mode, both ways.
    func testChangingAFoldersModeReachesTheOpenComposer() async throws {
        let rig = paneRig()
        _ = useTemporaryCopiesFolder()
        let git = try makeGitProject("mode-app")
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        let project = controller.createProject(ProjectSheetResult(name: "Mode app", icon: .stamp(.bolt, .ochre),
                                                                  folders: [paneFolder(git, ownCopy: false)], coordinator: nil))
        remember(project.id)
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        XCTAssertEqual(panes.chat?.workplace.mode, .sameFolder)

        AereProjects.edit(project.id) { $0.folders[0].mode = .ownCopy }
        let copied = await waitUntil(timeout: 10) { panes.chat?.workplace.mode == .ownCopy && panes.chat?.phase == .ready }
        XCTAssertTrue(copied, "now each thread gets its own copy: \(String(describing: panes.chat?.workplace.mode))")
        try await paneSend("Check the copy", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(panes.chat?.workplace.mode, .ownCopy)

        // And back: a new chat box works right in the folder again.
        AereProjects.edit(project.id) { $0.folders[0].mode = .inPlace }
        panes.threadBoxRequested = true  // (PR 4) a new thread box, not the coordinator page
        // (Agent experience PR A) On a project's page the pane's own header (and its +) is the page's header.
        try XCTUnwrap(panes.view?.newChatButton).performClick(nil)
        let inPlace = await waitUntil(timeout: 10) { panes.chat?.isNewChat == true && panes.chat?.workplace.mode == .sameFolder }
        XCTAssertTrue(inPlace, "\(String(describing: panes.chat?.workplace.mode))")
    }

    /// (Nightly review B2) Hand to from a workbench thread that ended meanwhile: the new thread gets a workbench of its own, never the
    /// one being taken apart.
    func testHandToFromAnEndedWorkbenchThreadGetsItsOwnWorkbench() async throws {
        let rig = paneRig()
        _ = useTemporaryCopiesFolder()
        let git = try makeGitProject("handed-app")
        let plain = try makePlainFolder("handed-notes")
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        let project = controller.createProject(ProjectSheetResult(name: "Handed bench", icon: .stamp(.flag, .red),
                                                                  folders: [paneFolder(git), paneFolder(plain)], coordinator: nil))
        remember(project.id)
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let source = try XCTUnwrap(panes.chat)
        let oldBench = try XCTUnwrap(source.workplace.workbench)
        try await paneSend("Tidy the notes", controller: controller, window: window)
        _ = await paneWaitTurn(controller)

        AgentPaneController.testCopyAnswer = true
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.testCopyAnswer = nil } }
        controller.handOff(source, to: .claude)
        // It ends before the other agent has started.
        panes.closeChat(source, ask: false)
        let started = await waitUntil(timeout: 10) {
            panes.chats.contains { $0 !== source && $0.projectSpaceID == project.id && $0.workplace.workbench != nil }
        }
        XCTAssertTrue(started)
        // (2026-12-16) The page went back to the coordinator when the thread ended.
        let next = try XCTUnwrap(panes.chats.first { $0 !== source && $0.projectSpaceID == project.id && !$0.isCoordinator })
        XCTAssertEqual(next.workplace.mode, .workbench, "a workbench, not the old one as a plain folder")
        XCTAssertNotEqual(next.workplace.workbench, oldBench, "a workbench of its own")
    }

    /// (Nightly review B6) Switch agent on a workbench thread shares the workbench, so the earlier chat rests: two
    /// agents never edit the same copies at once.
    func testSwitchingAgentOnAWorkbenchThreadRestsTheEarlierChat() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []  // its sessions reopen, so it can rest
        _ = useTemporaryCopiesFolder()
        let git = try makeGitProject("switch-app")
        let plain = try makePlainFolder("switch-notes")
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        let project = controller.createProject(ProjectSheetResult(name: "Switch bench", icon: .stamp(.leaf, .moss),
                                                                  folders: [paneFolder(git), paneFolder(plain)], coordinator: nil))
        remember(project.id)
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let old = try XCTUnwrap(panes.chat)
        let bench = try XCTUnwrap(old.workplace.workbench)
        try await paneSend("Tidy the notes", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(old.phase, .ready)

        let others = panes.chats.filter { $0 !== old }.count
        panes.switchAgent(of: old, to: rig.launcher.choiceList[0])
        func next() -> AgentPaneChat? { panes.chats.first { $0 !== old && $0.projectKey == old.projectKey } }
        let switched = await waitUntil(timeout: 8) { next()?.workplace.workbench != nil }
        XCTAssertTrue(switched)
        XCTAssertEqual(panes.chats.count, others + 1, "in its place, as the same thread")
        XCTAssertEqual(next()?.workplace.workbench, bench, "it works in the same workbench")
        XCTAssertEqual(old.phase, .resting, "the earlier chat rests while the other works in its workbench")
    }

    /// (Nightly review B5) The Lead's `workplace` overrides each folder's own mode both ways: `own_copy` on a folder set
    /// to work in place gives a copy, `project_folder` on the one folder of several still there gives the folder itself.
    func testTheLeadsWorkplaceOverridesEachFoldersMode() async throws {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let git = try makeGitProject("override-app")
        let inPlace = AereProject(profileID: UUID(), name: "Override", icon: .stamp(.star, .ink),
                                  folders: [AereProject.Folder(path: git.path, mode: .inPlace, isGit: true)], coordinator: nil)
        let asSet = await ProjectSpaces.workplaceSaying(for: inPlace)
        XCTAssertEqual(asSet.place.mode, .sameFolder, "no argument: the folder's own mode")
        let copied = await ProjectSpaces.workplaceSaying(for: inPlace, ownCopy: true)
        XCTAssertEqual(copied.place.mode, .ownCopy, "own_copy gives a copy")

        let gone = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)", isDirectory: true)
        let onePresent = AereProject(profileID: UUID(), name: "One left", icon: .stamp(.star, .ink),
                                     folders: [AereProject.Folder(path: git.path, mode: .ownCopy, isGit: true),
                                               AereProject.Folder(path: gone.path, mode: .inPlace, isGit: false)],
                                     coordinator: nil)
        let own = await ProjectSpaces.workplaceSaying(for: onePresent)
        XCTAssertEqual(own.place.mode, .ownCopy)
        XCTAssertNotNil(own.notice, "it says a folder is missing")
        // (PR 550) Non-UI callers cannot downgrade a locked .ownCopy folder to .sameFolder; explicit UI override can.
        let blocked = await ProjectSpaces.workplaceSaying(for: onePresent, ownCopy: false)
        XCTAssertEqual(blocked.place.mode, .ownCopy, "non-UI callers cannot downgrade ownCopy")
        let inFolder = await ProjectSpaces.workplaceSaying(for: onePresent, ownCopy: false, allowFolderOverride: true)
        XCTAssertEqual(inFolder.place.mode, .sameFolder, "explicit UI override works right in the folder")
        XCTAssertEqual(inFolder.place.folder?.standardizedFileURL, git.standardizedFileURL)
    }

    func testOnlyAgentsThatTakeThemGetTheOtherFolders() async throws {
        let scratch = try makeScratch()
        let one = scratch.folder.appendingPathComponent("one", isDirectory: true)
        let two = scratch.folder.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        for advertises in [true, false] {
            let launch = try fakeLaunch(advertises ? ["--additional-dirs"] : [], scratch: scratch)
            let client = ACPClient(launch: launch, projectFolder: scratch.folder)
            let log = AgentChatLog(client)
            let info = try await client.start()
            XCTAssertEqual(info.acceptsAdditionalDirectories, advertises)
            _ = try await client.newSession(AgentChatSessionOptions(
                mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: scratch.folder,
                // (PR 3 review) Doubles, the working folder itself and a folder that's gone are left out.
                additionalDirectories: [one, two, one, scratch.folder, scratch.folder.appendingPathComponent("gone")]))
            _ = try await ask(client, "roots")
            _ = await waitUntil { log.text.contains("roots:") }
            if advertises {
                XCTAssertTrue(log.text.contains("\"additional\": [\"\(one.path)\", \"\(two.path)\"]"), log.text)
            } else {
                XCTAssertTrue(log.text.contains("\"additional\": null"), "an agent that doesn't say so gets none: \(log.text)")
            }
            await client.close()
        }
    }

    /// (PR 3 review) A folder inside a bigger git project, a hidden folder name, and an own copy that can't be made.
    func testAWorkbenchSaysHowItsFoldersWereSetUp() async throws {
        _ = useTemporaryCopiesFolder()
        let repo = try makeGitProject("big-repo")
        let sub = repo.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "x\n".write(to: sub.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: repo)
        try git(["commit", "-q", "-m", "site"], in: repo)
        let hidden = try makePlainFolder("hidden-parent").appendingPathComponent(".config", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let plain = try makePlainFolder("not-git")
        let place = AgentChatWorkplace.workbench([.init(folder: sub, ownCopy: true), .init(folder: hidden, ownCopy: false),
                                                  .init(folder: plain, ownCopy: true)], project: "Notes")
        let made = try await AgentWorkbench.make(place, agent: "claude")
        addTeardownBlock { _ = try? await AgentWorkbench.remove(made, discardChanges: true) }
        let parts = try XCTUnwrap(made.parts)
        XCTAssertEqual(parts[0].subpath, "site")
        XCTAssertEqual(parts[0].realFolder?.lastPathComponent, "site", "the agent is told the folder inside the copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(parts[0].realFolder).appendingPathComponent("index.html").path))
        XCTAssertEqual(parts[1].entry?.lastPathComponent, "config", "never a hidden entry name")
        XCTAssertEqual(parts[2].copyFellBack, true)
        XCTAssertFalse(parts[2].ownCopy)
        let note = try XCTUnwrap(AgentWorkbench.notes(for: made))
        XCTAssertTrue(note.contains("not-git has no saved versions"), note)
        XCTAssertTrue(note.contains("part of a bigger git project"), note)
    }

    /// (PR 3 review) Chats outside projects stay in their profile; the Command Bar opens projects by name.
    func testChatsStayInTheirProfileAndTheCommandBarOpensProjects() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneRecentChats.clear() } }
        let profile = controller.currentSpace.profileID
        var mine = AgentPaneLastChat(kind: .claude, sessionID: "mine-\(UUID().uuidString)", cwd: nil, title: "Mine")
        mine.profileID = profile
        mine.savedAt = Date()
        var other = AgentPaneLastChat(kind: .claude, sessionID: "other-\(UUID().uuidString)", cwd: nil, title: "Someone else's")
        other.profileID = UUID()
        other.savedAt = Date()
        let legacy = AgentPaneLastChat(kind: .claude, sessionID: "legacy-\(UUID().uuidString)", cwd: nil, title: "From before")
        [legacy, other, mine].forEach(AgentPaneRecentChats.record)
        controller.setProjectSide(.agents)
        window.layoutIfNeeded()
        let titles = controller.rootView.sidebar.projectSection.model?.chats.map(\.title) ?? []
        XCTAssertTrue(titles.contains("Mine"), "\(titles)")
        XCTAssertFalse(titles.contains("Someone else's"))
        XCTAssertFalse(titles.contains("From before"))

        let project = controller.createProject(ProjectSheetResult(name: "Garden planner", icon: .stamp(.leaf, .moss), folders: [],
                                                                  coordinator: nil))
        remember(project.id)
        CommandBarSuggestion.projects = [(project.id, project.name, project.icon)]
        addTeardownBlock { MainActor.assumeIsolated { CommandBarSuggestion.projects = [] } }
        let rows = CommandBarSuggestion.suggestions(for: "garden", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s", commands: [])
        let row = try XCTUnwrap(rows.first { $0.kind == .project })
        XCTAssertEqual(row.title, "Garden planner")
        XCTAssertEqual(row.subtitle, "Open project")
        XCTAssertEqual(row.action, .openProject(project.id))
        XCTAssertEqual(row.projectIcon, .stamp(.leaf, .moss))
        let listed = CommandBarSuggestion.suggestions(for: "project", entries: [], spaces: [], history: [],
                                                      searchTemplate: "https://duckduckgo.com/?q=%s", commands: [.newProject])
        XCTAssertTrue(listed.contains { $0.action == .openProject(project.id) }, "\"project\" lists them")
        controller.openProjectPage(nil)
        XCTAssertNil(controller.openProjectID)
        controller.commit(row, mode: .currentTab)
        XCTAssertEqual(controller.openProjectID, project.id)
    }

    /// (2026-12-25) The new chat's Recent named the chats of every profile: now this window's profile only, also right after
    /// the window goes to a Space of another one.
    func testRecentListsOnlyTheProfilesChats() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let home = controller.currentSpace
        let work = try controller.workspace.createProfileWithSpace(name: "Work")
        addTeardownBlock { @MainActor in try? controller.workspace.deleteProfile(work.profile.id) }
        for (title, profile) in [("From before", nil), ("Work plan", work.profile.id), ("Home notes", home.profileID)] as [(String, UUID?)] {
            var saved = AgentPaneLastChat(kind: .claude, sessionID: "saved-\(UUID().uuidString)", cwd: nil, title: title)
            saved.profileID = profile
            AgentPaneRecentChats.record(saved)
        }
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("Plan my trip", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let titles = { self.paneRecentRows(controller).map(\.item.title) }
        let panes = controller.agentPaneController
        // (Recent is there before the box's agent.)
        _ = await waitUntil(timeout: 5) { titles().count == 2 && panes.chat?.isNewChat == true }
        XCTAssertEqual(titles(), ["Plan my trip", "Home notes"])
        XCTAssertEqual(panes.chat?.profileID, home.profileID)

        window.makeFirstResponder(nil)
        controller.switchToSpace(work.space.id)
        XCTAssertEqual(titles(), ["Work plan"], "neither the open chat nor the saved ones of the other profile")
        XCTAssertFalse(panes.hasFocus, "the keyboard stays where it was")
        XCTAssertEqual(panes.chat?.isNewChat, true)
        XCTAssertEqual(panes.chat?.profileID, work.profile.id, "what is written here is a chat of this profile")

        // The profile goes from under the window.
        try controller.workspace.deleteProfile(work.profile.id)
        XCTAssertEqual(controller.currentSpace.profileID, home.profileID)
        XCTAssertEqual(titles(), ["Plan my trip", "Home notes"])
        XCTAssertEqual(panes.chat?.profileID, home.profileID)
        XCTAssertEqual(panes.chats.count, 2, "the empty boxes went")
    }

    // MARK: Every Space

    func testEverySpaceHasTheAgentsSideWithProjectsAndChats() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let remember = projectsCleanup(controller)
        let project = controller.createProject(ProjectSheetResult(name: "Everywhere", icon: .stamp(.globe, .moss), folders: [],
                                                                  coordinator: nil))
        remember(project.id)
        let plain = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Plain"), theme: .red,
                                                         profileID: controller.currentSpace.profileID)
        controller.switchToSpace(plain.id)
        controller.spaceSlide.finishNow()
        XCTAssertEqual(controller.projectSide, .tabs, "an ordinary Space shows its tabs first")
        XCTAssertNil(controller.openProject, "the project opened in another Space isn't open here")

        // ⌘J (a real key equivalent): the Agents side, with the profile's projects.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: [.command], keyCode: 38, in: window))
        XCTAssertEqual(controller.projectSide, .agents)
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertFalse(section.isHidden)
        XCTAssertTrue(section.model?.projects.contains { $0.id == project.id } ?? false)
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.newChat", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.newProject", in: window))

        // A chat outside projects lists under Chats.
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertNil(chat.projectSpaceID)
        try await paneSend("What's new in Safari?", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 3) { section.chatRows.count >= 1 }
        XCTAssertEqual(section.chatRows.first?.title, "What's new in Safari?")

        // A project row opens its page here; ⌘J goes back to the tabs.
        paneClick(try XCTUnwrap(section.projectRows.first { $0.title == "Everywhere" }), in: window)
        XCTAssertEqual(controller.openProjectID, project.id)
        XCTAssertTrue(controller.agentPaneController.newChatPlaceholder.contains("Everywhere"),
                      controller.agentPaneController.newChatPlaceholder)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: [.command], keyCode: 38, in: window))
        XCTAssertEqual(controller.projectSide, .tabs)
    }
}
