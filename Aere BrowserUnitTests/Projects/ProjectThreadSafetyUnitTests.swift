@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-18, thread "Keep project threads from overwriting each other") The pieces of `ProjectThreadSafety` that need
/// no window or agent: which folders a workplace works right in, when two folders overlap, git's status paths, the
/// skill's new rules. (The flows are in AgentPaneE2ETests+ThreadSafety.)
@MainActor
final class ProjectThreadSafetyUnitTests: AereUnitTestCase {
    func testOnlyFoldersWorkedRightInCanBeShared() {
        let folder = URL(fileURLWithPath: "/tmp/recipes", isDirectory: true)
        XCTAssertEqual(ProjectThreadSafety.directFolders(of: .sameFolder(folder)), [folder])
        var copy = AgentChatWorkplace.ownCopy(of: folder)
        copy.copy = URL(fileURLWithPath: "/tmp/copies/recipes-1/claude-3f2a", isDirectory: true)
        XCTAssertEqual(ProjectThreadSafety.directFolders(of: copy), [], "its own copy is nobody else's")
        XCTAssertEqual(ProjectThreadSafety.directFolders(of: .none), [])
        let notes = URL(fileURLWithPath: "/tmp/notes", isDirectory: true)
        let bench = AgentChatWorkplace.workbench([.init(folder: folder, ownCopy: true), .init(folder: notes, ownCopy: false)], project: "Recipes")
        XCTAssertEqual(ProjectThreadSafety.directFolders(of: bench), [notes], "a workbench shares only the folders it links")
    }

    func testFoldersOverlapWhenOneHoldsTheOther() {
        let root = URL(fileURLWithPath: "/tmp/recipes", isDirectory: true)
        XCTAssertTrue(ProjectThreadSafety.overlaps(root, URL(fileURLWithPath: "/tmp/recipes/", isDirectory: true)))
        XCTAssertTrue(ProjectThreadSafety.overlaps(root, root.appendingPathComponent("src", isDirectory: true)))
        XCTAssertTrue(ProjectThreadSafety.overlaps(root.appendingPathComponent("src", isDirectory: true), root))
        XCTAssertFalse(ProjectThreadSafety.overlaps(root, URL(fileURLWithPath: "/tmp/recipes-2", isDirectory: true)), "a name prefix isn't a parent")
    }

    func testStatusPathsAndNames() {
        let status = " M src/App.tsx\n?? notes.txt\nR  old.swift -> new.swift\n?? \"with space.txt\"\n"
        XCTAssertEqual(ProjectThreadSafety.paths(inStatus: status), ["src/App.tsx", "notes.txt", "new.swift", "with space.txt"])
        XCTAssertEqual(ProjectThreadSafety.paths(inStatus: ""), [])
        XCTAssertEqual(ProjectThreadSafety.list(["t1"]), "t1")
        XCTAssertEqual(ProjectThreadSafety.list(["t1", "you"]), "t1 and you")
        XCTAssertEqual(ProjectThreadSafety.list(["t1", "t2", "you"]), "t1, t2 and you")
    }

    func testTheSkillSaysHowToWorkBesideOtherThreads() {
        let text = ProjectSkill.text
        XCTAssertTrue(text.contains("## Working beside other threads"))
        XCTAssertTrue(text.contains("change the same file in your copy, never the real one"))
        XCTAssertTrue(text.contains("Don't use `git stash`"))
        XCTAssertTrue(text.contains("name files by their path in the project"))
        XCTAssertTrue(ProjectMCPTools.threadRole.hasPrefix("You are a thread of an Aere project"), "the fixed role still comes first")
    }

    func testThreadScratchFoldersAreKnown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-unit-\(UUID().uuidString)", isDirectory: true)
        AereProjects.scratchRootOverride = root
        defer {
            AereProjects.scratchRootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        let project = AereProject(id: UUID(), profileID: UUID(), name: "Errands", icon: .stamp(.star, .ink), folders: [], coordinator: nil)
        let one = try XCTUnwrap(AereProjects.threadScratch(for: project))
        let two = try XCTUnwrap(AereProjects.threadScratch(for: project))
        XCTAssertNotEqual(one, two)
        XCTAssertTrue(FileManager.default.fileExists(atPath: one.path))
        XCTAssertTrue(AereProjects.isThreadScratch(one))
        XCTAssertFalse(AereProjects.isScratchFolder(one))
        XCTAssertTrue(AereProjects.isScratchFolder(one.deletingLastPathComponent()))
        XCTAssertFalse(AereProjects.isThreadScratch(root.appendingPathComponent("thread-abc", isDirectory: true)), "not inside a project's")
    }
}
