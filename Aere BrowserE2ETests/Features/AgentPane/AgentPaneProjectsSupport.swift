@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agents redesign PR 3) Projects for tests: what "Make This a Project…" used to do, with the PR 3 model. The project
/// takes the Space's id (as a migrated project Space does), so `space.id` still names it, and opens on that Space's
/// Agents side (a Space with tabs of its own keeps its Tabs side, as before).
extension AgentPaneE2ETests {
    @discardableResult
    func paneMakeProject(_ controller: BrowserWindowController, _ spaceID: UUID, folder: URL?, name: String? = nil,
                         ownCopy: Bool? = nil) -> AereProject {
        let folders = folder.map { [paneFolder($0, ownCopy: ownCopy)] } ?? []
        return paneMakeProject(controller, spaceID, folders: folders, name: name)
    }

    @discardableResult
    func paneMakeProject(_ controller: BrowserWindowController, _ spaceID: UUID, folders: [AereProject.Folder],
                         name: String? = nil, icon: ProjectIcon = .stamp(.star, .ink)) -> AereProject {
        let space = controller.workspace.space(spaceID)
        let profileID = space?.profileID ?? controller.currentSpace.profileID
        let project: AereProject
        if var existing = AereProjects.project(spaceID) {
            existing.folders = folders
            existing.isArchived = false
            if let name { existing.name = name }
            AereProjects.update(existing)
            project = AereProjects.project(spaceID) ?? existing
        } else {
            project = AereProjects.create(name: name ?? folders.first.map { ProjectSpaces.name(of: $0.url) } ?? space?.name ?? "Project",
                                          icon: icon, folders: folders, coordinator: nil, profileID: profileID, id: spaceID)
            addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, spaceID) } }
        }
        // The test's window is new: without this, the project counts as open when Aere opened and its page comes up by itself.
        controller.showedFirstProjectPage = true
        AereProjects.setOpenProject(project.id, in: spaceID)
        let hasTabs = space.map { !controller.workspace.todayItems(in: $0).filter { $0.kind == .tab }.isEmpty } ?? false
        if !hasTabs { ProjectSides.set(.agents, for: spaceID) }
        if controller.hasAgentPaneController { controller.agentPaneController.projectContextChanged() }
        controller.reloadSidebar()
        return project
    }

    func paneFolder(_ url: URL, ownCopy: Bool? = nil) -> AereProject.Folder {
        let isGit = FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
        let own = ownCopy ?? isGit
        return AereProject.Folder(path: url.standardizedFileURL.path, mode: own && isGit ? .ownCopy : .inPlace, isGit: isGit)
    }
}

@MainActor
func paneRemoveProject(_ controller: BrowserWindowController, _ id: UUID) {
    for space in controller.workspace.spaces where AereProjects.openProject(in: space.id) == id {
        AereProjects.setOpenProject(nil, in: space.id)
    }
    AereProjects.delete(id)
}

/// (Agents redesign PR 4) The coordinator for tests.
extension AgentPaneE2ETests {
    /// Opens project `spaceID`'s page (its coordinator chat) and waits for the coordinator to be ready. The chat's
    /// saved transcripts go to a folder of the test's own.
    func paneCoordinator(_ controller: BrowserWindowController, _ spaceID: UUID, message: String? = nil) async throws -> AgentPaneChat {
        paneUseProjectChatFolder()
        controller.openProjectPage(spaceID)
        let ready = await waitUntil(timeout: 15) { ProjectSpaces.coordinator(in: spaceID)?.phase == .ready }
        XCTAssertTrue(ready, "The project's coordinator is ready")
        let coordinator = try XCTUnwrap(ProjectSpaces.coordinator(in: spaceID), "the project's page is its coordinator chat")
        if let message {
            XCTAssertTrue(coordinator.send(message, context: [], contextNames: nil))
            let answered = await waitUntil(timeout: 15) { coordinator.phase == .ready && coordinator.entries.count >= 2 }
            XCTAssertTrue(answered, "The coordinator answered '\(message)'")
        }
        return coordinator
    }

    /// Saved project chats go to a temporary folder (removed at the end), starting empty.
    func paneUseProjectChatFolder() {
        guard ProjectChatStore.folderOverride == nil || !(ProjectChatStore.folderOverride?.path.contains("aere-project-chats-") ?? false) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-project-chats-\(UUID().uuidString)", isDirectory: true)
        ProjectChatStore.folderOverride = folder
        ProjectChatStore.resetForTests()
        // (Coordinator inbox) Its file goes to the same temporary folder; notes for the coordinator wait an hour unless a
        // test says otherwise (so they don't add turns to tests about other things).
        ProjectInbox.folderOverride = folder.appendingPathComponent("Inbox", isDirectory: true)
        ProjectInbox.resetForTests()
        ProjectInbox.batchDelay = .seconds(3600)
        ProjectInbox.holdRecheck = .seconds(3600)
        ProjectInbox.isAppActive = { true }
        // Synchronous: an async teardown block deadlocks when a failure interrupts the test on the main thread.
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectChatStore.flushNow()
                ProjectInbox.flushNow()
                ProjectChatStore.folderOverride = nil
                ProjectInbox.folderOverride = nil
                ProjectInbox.resetForTests()
                ProjectChatStore.resetForTests()
                ProjectCoordinator.resetForTests()
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
}
