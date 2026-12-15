@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agent experience PR B) Deleting a project: the sheet's words for each count, the kept folder's name, and what
/// happens to a thread's own copy (kept: moved with git's record pointing at it; not kept: removed with its record).
extension AgentPaneUnitTests {
    private func deleteSummary(threads: Int = 3, rules: Int = 0, working: Int = 0, copies: Int = 0,
                               artifacts: (Int, Int64)? = nil) -> ProjectDeletion.Summary {
        ProjectDeletion.Summary(projectID: UUID(), name: "Aere Site", threads: threads, allowedRules: rules, working: working,
                                copies: (0..<copies).map { .init(label: "t\($0 + 1) · Fix", files: $0 + 1, url: URL(fileURLWithPath: "/tmp/c\($0)")) },
                                artifacts: artifacts.map { (count: $0.0, bytes: $0.1) })
    }

    func testTheDeleteSheetSaysExactlyWhatGoes() {
        XCTAssertEqual(deleteSummary().deletes, ["The coordinator chat", "3 threads and their chats", "Its reports"])
        XCTAssertEqual(deleteSummary(threads: 1, rules: 1).deletes,
                       ["The coordinator chat", "1 thread and its chat", "Its reports and the 1 thing threads may do without asking"])
        XCTAssertEqual(deleteSummary(rules: 2, artifacts: (5, 2_400_000)).deletes[2].hasPrefix("5 artifacts ("), true)
        XCTAssertEqual(deleteSummary(rules: 2).deletes.last, "Its reports and the 2 things threads may do without asking")
        XCTAssertNil(deleteSummary(artifacts: (0, 0)).deletes.first { $0.contains("artifact") }, "no artifacts, no line")

        XCTAssertNil(deleteSummary().workingWarning)
        XCTAssertEqual(deleteSummary(working: 1).workingWarning, "1 thread is working. It'll be stopped.")
        XCTAssertEqual(deleteSummary(working: 2).workingWarning, "2 threads are working. They'll be stopped.")

        XCTAssertNil(deleteSummary().copiesHeading)
        XCTAssertEqual(deleteSummary(copies: 1).copiesHeading, "1 thread's copy has changes that aren't committed:")
        XCTAssertEqual(deleteSummary(copies: 2).copiesHeading, "2 threads' copies have changes that aren't committed:")
        XCTAssertEqual(deleteSummary(copies: 2).copies.map(\.line), ["t1 · Fix · 1 file", "t2 · Fix · 2 files"])

        XCTAssertEqual(ProjectDeletedToastView.message(name: "Aere Site", keptCopies: 0), "Deleted Aere Site")
        XCTAssertEqual(ProjectDeletedToastView.message(name: "Aere Site", keptCopies: 2), "Deleted Aere Site · 2 copies kept")
        XCTAssertEqual(ProjectDeletion.threadLabel(number: 3, title: "Fix export"), "t3 · Fix export")
        XCTAssertEqual(ProjectDeletion.threadLabel(number: nil, title: ""), "A thread")
    }

    func testTheKeptFolderIsNamedForTheProjectAndTheDay() {
        let root = URL(fileURLWithPath: "/tmp/kept-test", isDirectory: true)
        ProjectDeletion.keptRootOverride = root
        defer { ProjectDeletion.keptRootOverride = nil }
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 14, hour: 12).date!
        XCTAssertEqual(ProjectDeletion.keptFolder(projectName: "Aere Site", date: day).path, "/tmp/kept-test/Aere Site-2026-12-14")
        XCTAssertEqual(ProjectDeletion.keptFolder(projectName: "a/b:c", date: day).lastPathComponent, "a-b-c-2026-12-14")
    }

    /// A repo with one commit and a worktree of it under a copies root of the test's own.
    private func deleteCopyRig() throws -> (repo: URL, copy: URL, root: URL, kept: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("aere-delete-\(UUID().uuidString)", isDirectory: true)
        let repo = base.appendingPathComponent("repo", isDirectory: true)
        let root = base.appendingPathComponent("copies", isDirectory: true)
        let kept = base.appendingPathComponent("kept", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("t1"), withIntermediateDirectories: true)
        func git(_ args: [String], in dir: URL) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir.path, "-c", "user.name=Test", "-c", "user.email=test@example.test"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " "))")
        }
        try git(["init", "-q"], in: repo)
        try "hello\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: repo)
        try git(["commit", "-q", "-m", "first"], in: repo)
        let copy = root.appendingPathComponent("t1/repo", isDirectory: true)
        try git(["worktree", "add", "-q", "-b", "aere/t1", copy.path], in: repo)
        try "changed\n".write(to: copy.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "new\n".write(to: copy.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        AgentWorktrees.rootOverride = root
        ProjectDeletion.keptRootOverride = kept
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            MainActor.assumeIsolated { ProjectDeletion.keptRootOverride = nil }
            try? FileManager.default.removeItem(at: base)
        }
        return (repo, copy, root, kept)
    }

    func testAKeptCopyMovesAndGitStillFindsIt() async throws {
        let rig = try deleteCopyRig()
        let files = await AgentWorktrees.uncommittedFileCount(in: rig.copy)
        XCTAssertEqual(files, 2, "one changed file, one new")
        let entry = try XCTUnwrap(AgentWorktrees.entryFolder(of: rig.copy))
        XCTAssertEqual(entry.deletingLastPathComponent().lastPathComponent, "worktrees")

        let day = Date()
        let folder = try XCTUnwrap(ProjectDeletion.settleCopies([rig.copy], keep: true, projectName: "Aere Site", date: day))
        XCTAssertEqual(folder, ProjectDeletion.keptFolder(projectName: "Aere Site", date: day))
        let moved = folder.appendingPathComponent("repo", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.copy.path))
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("NOTES.md"), encoding: .utf8), "new\n", "the work is kept")
        let pointer = try String(contentsOf: entry.appendingPathComponent("gitdir"), encoding: .utf8)
        XCTAssertEqual(pointer.trimmingCharacters(in: .whitespacesAndNewlines), moved.appendingPathComponent(".git").path,
                       "git's record points at the kept copy")
        let stillThere = await AgentWorktrees.uncommittedFileCount(in: moved)
        XCTAssertEqual(stillThere, 2, "git works in the kept copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.root.appendingPathComponent("t1").path), "its empty holder goes")
    }

    func testACopyNotKeptGoesWithItsRecordAndNothingElseIsTouched() async throws {
        let rig = try deleteCopyRig()
        let entry = try XCTUnwrap(AgentWorktrees.entryFolder(of: rig.copy))
        XCTAssertNil(ProjectDeletion.settleCopies([rig.copy], keep: false, projectName: "Aere Site", date: Date()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.path), "git's record of it goes too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.repo.appendingPathComponent("README.md").path), "the folder stays")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.kept.path))

        // Never anything outside Aere's copies.
        XCTAssertNil(ProjectDeletion.settleCopies([rig.repo], keep: false, projectName: "Aere Site", date: Date()))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.repo.path))
        XCTAssertNil(AgentWorktrees.entryFolder(of: rig.repo), "a repository has no worktree record")
    }
}
