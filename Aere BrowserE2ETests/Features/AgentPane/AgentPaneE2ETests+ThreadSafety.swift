@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-18, thread "Keep project threads from overwriting each other", PR 1) What keeps a project's threads from
/// overwriting or hiding each other's work (`ProjectThreadSafety`): a shared folder is said to the coordinator, a thread's
/// role line names its own copy, a stale start is said, `done` waits for a commit once, and a project with no folder gives
/// each thread a scratch folder of its own.
extension AgentPaneE2ETests {
    func testThreadsInAPlainFolderAreToldTheyShareIt() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("safety-plain")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)

        let first = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Write the README"])
        XCTAssertFalse(first.isError, first.text)
        XCTAssertTrue(first.text.contains("as you do, so you can overwrite each other's files"), first.text)
        let second = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Write the licence"])
        XCTAssertFalse(second.isError, second.text)
        XCTAssertTrue(second.text.contains("as t1 and you do, so they can overwrite each other's files: give each thread its own files."),
                      second.text)
        XCTAssertTrue(second.text.contains("Your task is its first message."), second.text)

        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 2 }
        let listed = await projectCall(mcp, "list_threads")
        XCTAssertTrue(listed.text.contains("(shared with t2 and you)"), listed.text)
        XCTAssertTrue(listed.text.contains("(shared with t1 and you)"), listed.text)

        // The thread's own role line: right in the folder, with whom, and to keep to its files.
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 8) { thread.session != nil }
        let hello = await projectRequest(try projectMCP(thread), "initialize", ["protocolVersion": "2025-06-18"])
        let instructions = ((hello?["result"] as? [String: Any])?["instructions"] as? String) ?? ""
        XCTAssertTrue(instructions.hasPrefix(ProjectMCPTools.threadRole), instructions)
        XCTAssertTrue(instructions.contains("You work right in"), instructions)
        XCTAssertTrue(instructions.contains("t2 and the coordinator also work there: change only the files your task is about."), instructions)

        // The project's settings say the folder is shared.
        let row = ProjectFolderRowView(identifier: "aere.test.folder", path: "/tmp/x")
        row.apply(AereProject.Folder(path: "/tmp/x", mode: .inPlace, isGit: false), missing: false)
        XCTAssertTrue((row.accessibilityValue() as? String ?? "").contains(ProjectFolderRowView.sharedLabel))
        row.apply(AereProject.Folder(path: "/tmp/x", mode: .ownCopy, isGit: true), missing: false)
        XCTAssertTrue((row.accessibilityValue() as? String ?? "").contains("Own copy per thread"))
    }

    func testAThreadsCopyIsNamedAndDoneWaitsForACommit() async throws {
        _ = paneRig()
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        let git = try makeGitProject("safety-git")
        let (controller, _, space, _) = try coordinatorProject("safety-git-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        // Something nobody committed in the real folder: the thread's copy won't have it.
        try "draft\n".write(to: git.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)

        let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Fix the README"])
        XCTAssertFalse(started.isError, started.text)
        XCTAssertTrue(started.text.contains("It works in its own copy of the project."), started.text)
        XCTAssertTrue(started.text.contains("has 1 uncommitted change (notes.txt) that the thread's copy doesn't have"), started.text)
        XCTAssertFalse(started.text.contains("overwrite each other's files"), "its own copy shares nothing")
        _ = await waitUntil(timeout: 8) { controller.rootView.pageNotice.message?.contains("uncommitted changes") == true }
        XCTAssertTrue(controller.rootView.pageNotice.message?.contains("uncommitted changes that the new thread's copy doesn't have") == true,
                      controller.rootView.pageNotice.message ?? "no notice")

        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 20) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        let copy = try XCTUnwrap(thread.workplace.copy)
        let branch = try XCTUnwrap(thread.workplace.branch)
        let threadMCP = try projectMCP(thread)
        let hello = await projectRequest(threadMCP, "initialize", ["protocolVersion": "2025-06-18"])
        let instructions = ((hello?["result"] as? [String: Any])?["instructions"] as? String) ?? ""
        XCTAssertTrue(instructions.contains("You work in your own copy of \(git.path) at \(copy.path) on branch \(branch)"), instructions)
        XCTAssertTrue(instructions.contains("change the same file in your copy"), instructions)

        // Done with a change nobody committed: reported, not done, and asked to commit.
        try "# fixed\n".write(to: copy.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let early = await projectCall(threadMCP, "report", ["text": "README fixed.", "done": true])
        XCTAssertFalse(early.isError, early.text)
        XCTAssertTrue(early.text.hasPrefix("Reported, but not marked done: your copy has 1 changed file nobody committed (README.md)."), early.text)
        XCTAssertFalse(thread.resolvesWhenTurnEnds)
        XCTAssertEqual(ProjectSpaces.allReports(in: space.id).last?.text, "README fixed.", "the report itself went through")
        XCTAssertNotNil(ProjectThreadSafety.heldWork(of: thread.projectKey))
        let row = ProjectThreadsModel.build(for: space.id, shown: nil).rows.first { $0.threadID == "t1" }
        XCTAssertTrue(row?.line.hasPrefix(ProjectThreadSafety.uncommittedLine) == true, row?.line ?? "no row")
        let listed = await projectCall(mcp, "list_threads")
        XCTAssertTrue(listed.text.contains("uncommitted changes"), listed.text)

        // Committed: done goes through, and the row is plain again.
        _ = try self.git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qam", "Fix the README"], in: copy)
        let done = await projectCall(threadMCP, "report", ["text": "README fixed and committed.", "done": true])
        XCTAssertFalse(done.isError, done.text)
        XCTAssertTrue(done.text.hasPrefix("Reported."), done.text)
        // (Beta 41 flake) Not the chat's flag: a turn that ends right after the done clears it (and resolves the thread).
        XCTAssertTrue(done.text.contains("Your thread is resolved when this turn ends"), done.text)
        XCTAssertNil(ProjectThreadSafety.heldWork(of: thread.projectKey))
    }

    func testASecondDoneGoesThroughAndTheKeptCopyIsSaid() async throws {
        _ = paneRig()
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        let git = try makeGitProject("safety-kept")
        let (controller, _, space, _) = try coordinatorProject("safety-kept-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)
        let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Try an idea"])
        XCTAssertFalse(started.isError, started.text)
        XCTAssertFalse(started.text.contains("uncommitted change"), "a clean folder isn't warned about")
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 20) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        let copy = try XCTUnwrap(thread.workplace.copy)
        try "idea\n".write(to: copy.appendingPathComponent("idea.txt"), atomically: true, encoding: .utf8)
        let threadMCP = try projectMCP(thread)
        let first = await projectCall(threadMCP, "report", ["text": "Tried it.", "done": true])
        XCTAssertTrue(first.text.hasPrefix("Reported, but not marked done"), first.text)
        // Asked once: the thread says why and reports done again.
        let second = await projectCall(threadMCP, "report", ["text": "It's a sketch to look at, not to commit.", "done": true])
        XCTAssertTrue(second.text.hasPrefix("Reported."), second.text)
        // (Beta 41 flake) Not the chat's flag: a turn that ends right after the done clears it (and resolves the thread).
        XCTAssertTrue(second.text.contains("Your thread is resolved when this turn ends"), second.text)

        // Resolved: the copy is kept for its work, and the row, list_threads and the coordinator say so.
        // (The turn's end may have resolved it already.)
        if !ProjectCoordinator.isResolved(thread) { controller.agentPaneController.resolveThread(thread, note: nil) }
        _ = await waitUntil(timeout: 15) { ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("ended with changes nobody committed") } }
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "the copy is kept")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("ended with changes nobody committed") },
                      ProjectInbox.waitingNotes(in: space.id).joined(separator: "\n"))
        let row = ProjectThreadsModel.build(for: space.id, shown: nil).rows.first { $0.threadID == "t1" }
        XCTAssertTrue(row?.line.hasSuffix(ProjectThreadSafety.keptLine) == true, row?.line ?? "no row")
        let listed = await projectCall(mcp, "list_threads")
        XCTAssertTrue(listed.text.contains("t1 (\(ProjectThreadSafety.keptLine) in"), listed.text)
    }

    func testEachThreadOfAProjectWithNoFolderGetsItsOwnScratch() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("safety-scratch")
        paneMakeProject(controller, space.id, folders: [])
        let project = try XCTUnwrap(AereProjects.project(space.id))
        let scratch = try XCTUnwrap(AereProjects.scratchFolder(for: project))
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        XCTAssertEqual(coordinator.workplace, .sameFolder(scratch), "the coordinator works in the project's scratch folder")
        let mcp = try projectMCP(coordinator)
        for task in ["Find A", "Find B"] {
            let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": task])
            XCTAssertFalse(started.isError, started.text)
            XCTAssertFalse(started.text.contains("overwrite each other's files"), started.text)
        }
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 2 }
        let folders = ProjectSpaces.threads(in: space.id).compactMap(\.workplace.folder)
        XCTAssertEqual(folders.count, 2)
        XCTAssertNotEqual(folders[0], folders[1], "each thread its own")
        for folder in folders {
            XCTAssertEqual(folder.deletingLastPathComponent().standardizedFileURL, scratch.standardizedFileURL, "inside the project's scratch")
            XCTAssertTrue(AereProjects.isThreadScratch(folder))
            XCTAssertFalse(AereProjects.isScratchFolder(folder))
        }
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        XCTAssertEqual(ProjectThreadSafety.placeSentence(of: thread), "You work in a scratch folder of your own, \(folders[0].path).")
        for folder in folders { XCTAssertTrue(AgentWorkplaceMemory.isFolder(folder.path), "made when the thread started") }
        // (Play-test review) A thread started with @agent from the Command Bar gets its own scratch folder too, made.
        controller.startAgentThread(.claude, task: "Find C")
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 3 }
        let third = try XCTUnwrap(ProjectSpaces.threads(in: space.id).compactMap(\.workplace.folder).first { !folders.contains($0) })
        XCTAssertTrue(AereProjects.isThreadScratch(third))
        XCTAssertTrue(AgentWorkplaceMemory.isFolder(third.path), "the @agent thread's scratch folder is there to start in")
    }
}
