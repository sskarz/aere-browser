@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (iPhone) What a device may do to this Mac's threads and chats: the same as their menu here, and nothing to a project's own chat.
@MainActor
final class RemoteHostEditsUnitTests: AereUnitTestCase {
    private var folder: URL!
    private var project: UUID!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-edits-\(UUID().uuidString)")
        ProjectChatStore.folderOverride = folder
        AereSettings.shared.defaults.set(true, forKey: AereSettings.agentsEnabledKey)
        AgentChatRemoval.testAgentDelete = { _, _ in .deleted }
        project = AereProjects.create(name: "Community", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                      coordinator: nil, profileID: UUID()).id
    }

    override func tearDown() async throws {
        ProjectDeletion.resetForTests()
        AgentChatRemoval.resetForTests()
        AgentChatNames.clear()
        AgentPaneRecentChats.forget { _ in true }
        AereProjects.delete(project)
        ProjectChatStore.flushNow()
        ProjectChatStore.folderOverride = nil
        try? FileManager.default.removeItem(at: folder)
        AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsEnabledKey)
        try await super.tearDown()
    }

    private func saveThread(_ role: ProjectChatRecord.Role = .thread) -> UUID {
        let key = UUID()
        ProjectChatStore.save(ProjectChatRecord(key: key, projectID: project, role: role, kind: .codex, sessionID: "s-\(key)", updatedAt: Date()))
        return key
    }

    func testASavedThreadIsRenamedResolvedReopenedAndDeleted() async {
        let key = saveThread()
        var problem = await RemoteHostEdits.make(.rename("  Fix\nthe build "), in: key)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectChatStore.record(key)?.title, "Fix the build")
        problem = await RemoteHostEdits.make(.rename(" \n"), in: key)
        XCTAssertNotNil(problem)
        XCTAssertEqual(ProjectChatStore.record(key)?.title, "Fix the build")

        problem = await RemoteHostEdits.make(.resolve, in: key)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, true)
        problem = await RemoteHostEdits.make(.reopen, in: key)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, false)

        problem = await RemoteHostEdits.make(.close, in: key)
        XCTAssertNotNil(problem, "only a chat outside projects is closed")
        problem = await RemoteHostEdits.make(.delete, in: key)
        XCTAssertNil(problem)
        XCTAssertTrue(ProjectDeletion.isHidden(thread: key))
        problem = await RemoteHostEdits.make(.delete, in: key)
        XCTAssertNil(problem, "asked twice")
        problem = await RemoteHostEdits.make(.rename("Again"), in: key)
        XCTAssertNotNil(problem)
    }

    func testAProjectsOwnChatIsLeftAlone() async {
        let key = saveThread(.coordinator)
        for edit in [RemoteChatEdit.rename("Mine"), .resolve, .reopen, .close, .delete] {
            let problem = await RemoteHostEdits.make(edit, in: key)
            XCTAssertEqual(problem, RemoteHostEdits.coordinatorStays)
        }
        XCTAssertFalse(ProjectDeletion.isHidden(thread: key))
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, false)
    }

    func testAChatOutsideProjectsThatSleepsIsRenamedClosedAndDeleted() async throws {
        for id in ["closed", "deleted"] { AgentPaneRecentChats.record(AgentPaneLastChat(kind: .codex, sessionID: id, cwd: nil, title: "Chat \(id)")) }
        func key(_ id: String) throws -> UUID { try XCTUnwrap(ProjectSpaces.savedChats().first { $0.sessionID == id }?.wireKey) }
        let closed = try key("closed"), deleted = try key("deleted")

        var problem = await RemoteHostEdits.make(.rename("Taxes"), in: closed)
        XCTAssertNil(problem)
        XCTAssertEqual(AgentChatNames.name(of: "closed", kind: .codex), "Taxes")
        problem = await RemoteHostEdits.make(.resolve, in: closed)
        XCTAssertEqual(problem, RemoteHostEdits.onlyThreads)
        problem = await RemoteHostEdits.make(.close, in: closed)
        XCTAssertNil(problem)
        XCTAssertFalse(ProjectSpaces.savedChats().contains { $0.sessionID == "closed" })
        XCTAssertFalse(ProjectDeletion.isHidden(session: "closed", kind: .codex), "closed, not deleted")
        problem = await RemoteHostEdits.make(.delete, in: closed)
        XCTAssertEqual(problem, RemoteHostActions.gone, "a phone isn't told that it is deleted")
        problem = await RemoteHostEdits.make(.close, in: closed)
        XCTAssertNil(problem, "asked twice")

        problem = await RemoteHostEdits.make(.delete, in: deleted)
        XCTAssertNil(problem)
        XCTAssertTrue(ProjectDeletion.isHidden(session: "deleted", kind: .codex))
        problem = await RemoteHostEdits.make(.delete, in: deleted)
        XCTAssertNil(problem, "asked twice")
    }
}
