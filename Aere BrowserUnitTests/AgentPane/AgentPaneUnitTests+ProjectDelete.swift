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

        XCTAssertEqual(ProjectDeletion.deletedMessage(name: "Aere Site", keptCopies: 0), "Deleted Aere Site")
        XCTAssertEqual(ProjectDeletion.deletedMessage(name: "Aere Site", keptCopies: 2), "Deleted Aere Site · 2 copies kept")
        XCTAssertEqual(ProjectDeletion.threadQuestion("t3", agent: "Codex", loss: .work, files: 0),
                       "Delete t3? Codex is working on it. Undo brings the chat back, but not this work. Its artifacts stay.")
        XCTAssertEqual(ProjectDeletion.threadQuestion("t3", agent: "Codex", loss: .session, files: 1),
                       "Delete t3? Codex has no saved session of it. Undo brings the chat back, but Codex starts over from a summary. "
                           + "Its artifacts stay. Its uncommitted file is kept in ~/.aere/kept.")
        XCTAssertTrue(ProjectDeletion.threadQuestion("t3", agent: "Codex", loss: .work, files: 4)
            .hasSuffix(" Its 4 uncommitted files are kept in ~/.aere/kept."))
        XCTAssertEqual(ProjectDeletion.threadLabel(number: 3, title: "Fix export"), "t3 · Fix export")
        XCTAssertEqual(ProjectDeletion.threadLabel(number: nil, title: ""), "A thread")
    }

    /// (Managing things) The sheet comes only when Undo can't bring everything back, and says what that is.
    func testAProjectIsAskedAboutOnlyWhenSomethingCantComeBack() {
        XCTAssertFalse(deleteSummary(threads: 12, rules: 2, artifacts: (5, 100)).asks)
        XCTAssertTrue(deleteSummary(working: 1).asks)
        XCTAssertTrue(deleteSummary(copies: 1).asks, "its work folder")
        var summary = deleteSummary()
        summary.coordinatorWorks = true
        XCTAssertTrue(summary.asks)
        XCTAssertEqual(summary.workingWarning, "The coordinator is working. It'll be stopped.")
        summary = deleteSummary(working: 2)
        summary.coordinatorWorks = true
        summary.unsaved = 1
        XCTAssertEqual(summary.workingWarning, "The coordinator and 2 threads are working. They'll be stopped. "
            + "1 chat's agent has no saved session: after Undo it starts over from a summary.")
        XCTAssertEqual(summary.keeps.count, 2)
        summary.keepers = [.antigravity]
        XCTAssertEqual(summary.keeps.last, "Antigravity’s own copies of its chats")
    }

    func testTheKeptFolderIsNamedForTheProjectAndTheDay() {
        let root = URL(fileURLWithPath: "/tmp/kept-test", isDirectory: true)
        ProjectDeletion.keptRootOverride = root
        defer { ProjectDeletion.keptRootOverride = nil }
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 14, hour: 12).date!
        XCTAssertEqual(ProjectDeletion.keptFolder(projectName: "Aere Site", date: day).path, "/tmp/kept-test/Aere Site-2026-12-14")
        XCTAssertEqual(ProjectDeletion.keptFolder(projectName: "a/b:c", date: day).lastPathComponent, "a-b-c-2026-12-14")
        let long = ProjectDeletion.keptFolder(projectName: String(repeating: "👩‍👩‍👧‍👦", count: 80), date: day).lastPathComponent
        XCTAssertLessThanOrEqual(long.utf8.count, 211, "fits a folder name, never cut inside a letter")
        XCTAssertTrue(long.hasPrefix("👩‍👩‍👧‍👦") && long.hasSuffix("👩‍👩‍👧‍👦-2026-12-14"))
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

    private func worktree(_ rig: (repo: URL, copy: URL, root: URL, kept: URL)) -> ProjectDeletion.Worktree {
        ProjectDeletion.Worktree(label: "t1 · Fix", url: rig.copy, projects: [rig.repo], workplace: nil)
    }

    func testAKeptCopyMovesAndGitStillFindsIt() async throws {
        let rig = try deleteCopyRig()
        let files = await AgentCopyContents.check(rig.copy).files
        XCTAssertEqual(files, 2, "one changed file, one new")
        let entry = try XCTUnwrap(AgentWorktrees.entry(of: rig.copy, in: [rig.repo]))
        XCTAssertEqual(entry.deletingLastPathComponent().lastPathComponent, "worktrees")

        let day = Date()
        let moved = try XCTUnwrap(ProjectDeletion.move(worktree(rig), name: "Aere Site", date: day))
        XCTAssertEqual(moved.deletingLastPathComponent().path, ProjectDeletion.keptFolder(projectName: "Aere Site", date: day).path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.copy.path))
        XCTAssertEqual(ProjectDeletion.keptPlaces[rig.copy.path], moved, "Show in Finder finds it")
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("NOTES.md"), encoding: .utf8), "new\n", "the work is kept")
        XCTAssertEqual(AgentWorktrees.entry(of: moved, in: [rig.repo])?.path, entry.path, "git's record points at the kept copy")
        let stillThere = await AgentCopyContents.check(moved).files
        XCTAssertEqual(stillThere, 2, "git works in the kept copy")
    }

    /// (Review 5) A quit while a removed copy's files go leaves no half copy in the copies folder (where Saved copies
    /// would list it as one with changes); the next launch finishes it.
    func testARemovalCutShortByAQuitIsFinishedAtTheNextLaunch() async throws {
        let rig = try deleteCopyRig()
        ProjectDeletion.testStopsBeforeDeleting = true
        defer { ProjectDeletion.testStopsBeforeDeleting = false }
        let isGone = await ProjectDeletion.remove(worktree(rig))
        XCTAssertTrue(isGone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.copy.path), "it left the copies folder in one step")
        let listed = await AgentSavedCopies.find(copies: rig.root, kept: rig.kept)
        XCTAssertEqual(listed.map(\.url.path), [], "nothing half-deleted is listed")
        let left = try FileManager.default.contentsOfDirectory(atPath: AgentWorktrees.removingFolder.path)
        XCTAssertEqual(left.count, 1)

        _ = await AgentWorktrees.sweepLeftoverCopies()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: AgentWorktrees.removingFolder.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.repo.appendingPathComponent("README.md").path), "the folder stays")
    }

    func testACopyNotKeptGoesWithItsRecordAndNothingElseIsTouched() async throws {
        let rig = try deleteCopyRig()
        let entry = try XCTUnwrap(AgentWorktrees.entry(of: rig.copy, in: [rig.repo]))
        let isGone = await ProjectDeletion.remove(worktree(rig))
        XCTAssertTrue(isGone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.path), "git's record of it goes too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.repo.appendingPathComponent("README.md").path), "the folder stays")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.kept.path))

        // Never anything outside Aere's copies.
        let isRepoGone = await ProjectDeletion.remove(.init(label: "", url: rig.repo, projects: [rig.repo], workplace: nil))
        XCTAssertFalse(isRepoGone)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.repo.path))
        XCTAssertFalse(AgentWorktrees.isWorktreeFolder(rig.repo), "a repository isn't a worktree")
    }

    /// (Review H1) The agent rewrote its copy's `.git` file to name one of the person's folders: that folder is neither
    /// removed nor written to, whether the copy is kept or not.
    func testACopysOwnGitFileIsNeverTrusted() async throws {
        for keep in [true, false] {
            let rig = try deleteCopyRig()
            let fm = FileManager.default
            let mine = rig.repo.deletingLastPathComponent().appendingPathComponent("src/worktrees/mine", isDirectory: true)
            try fm.createDirectory(at: mine, withIntermediateDirectories: true)
            try "precious".write(to: mine.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
            let real = try XCTUnwrap(AgentWorktrees.entry(of: rig.copy, in: [rig.repo]))
            try "gitdir: \(mine.path)\n".write(to: rig.copy.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
            XCTAssertEqual(AgentWorktrees.entry(of: rig.copy, in: [rig.repo])?.path, real.path, "the project's record, not the copy's word")
            if keep {
                XCTAssertNotNil(ProjectDeletion.move(worktree(rig), name: "Aere Site", date: Date()))
            } else {
                let isGone = await ProjectDeletion.remove(worktree(rig))
        XCTAssertTrue(isGone)
            }
            XCTAssertEqual(try String(contentsOf: mine.appendingPathComponent("gitdir"), encoding: .utf8), "precious")
        }
    }

    /// Without a record in one of the project's repositories, or behind a link out of the copies folder, nothing happens.
    func testAFolderThatIsntTheProjectsCopyIsLeftAlone() async throws {
        let rig = try deleteCopyRig()
        let fm = FileManager.default
        let stranger = ProjectDeletion.Worktree(label: "", url: rig.copy, projects: [rig.root], workplace: nil)
        let isGone = await ProjectDeletion.remove(stranger)
        XCTAssertFalse(isGone)
        XCTAssertNil(ProjectDeletion.move(stranger, name: "Aere Site", date: Date()))
        XCTAssertTrue(fm.fileExists(atPath: rig.copy.appendingPathComponent("NOTES.md").path))

        let outside = rig.repo.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside.appendingPathComponent("repo"), withIntermediateDirectories: true)
        let link = rig.root.appendingPathComponent("t9", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertTrue(AgentWorktrees.isAereCopy(link.appendingPathComponent("repo")))
        XCTAssertFalse(AgentWorktrees.isInsideCopies(link.appendingPathComponent("repo")), "the link leads out")
    }

    /// (Review L4) Records with relative paths (git's `worktree.useRelativePaths`) are read from where they are.
    func testRelativeRecordsAreResolved() throws {
        let rig = try deleteCopyRig()
        let entry = try XCTUnwrap(AgentWorktrees.entry(of: rig.copy, in: [rig.repo]))
        try "../../../../copies/t1/repo/.git\n".write(to: entry.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentWorktrees.entry(of: rig.copy, in: [rig.repo])?.path, entry.path)
        // A project that is a folder inside the repository, and one that is itself a worktree, share its records.
        let inner = rig.repo.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        XCTAssertEqual(AgentWorktrees.entry(of: rig.copy, in: [inner])?.path, entry.path)
        XCTAssertEqual(AgentWorktrees.commonGitFolder(of: rig.copy)?.resolvingSymlinksInPath().path,
                       rig.repo.appendingPathComponent(".git").resolvingSymlinksInPath().path)
    }
}
