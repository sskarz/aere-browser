@testable import Aere_Browser
import Foundation
import XCTest

/// (Managing things, part 5) Settings ▸ AI Agents ▸ Saved copies: what is listed, what the question says, and that removing moves
/// the one folder to the Trash and nothing else. Every folder, git project and the "Trash" is in a temporary folder of the test's own.
@MainActor
final class AgentSavedCopiesUnitTests: XCTestCase {
    private var base: URL!
    private var copies: URL { base.appendingPathComponent("copies", isDirectory: true) }
    private var kept: URL { base.appendingPathComponent("kept", isDirectory: true) }
    private var trash: URL { base.appendingPathComponent("trash", isDirectory: true) }
    private let realTrash = AgentSavedCopies.trash

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("aere-saved-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        AgentWorktrees.rootOverride = copies
        ProjectDeletion.keptRootOverride = kept
        let trash = trash
        AgentSavedCopies.trash = { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }
    }

    override func tearDown() async throws {
        AgentSavedCopies.trash = realTrash
        AgentWorktrees.rootOverride = nil
        ProjectDeletion.keptRootOverride = nil
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    private func folder(_ relative: String) throws -> URL {
        let url = base.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testListsKeptCopiesOwnCopiesAndWorkbenchesButNoLinks() async throws {
        try folder("kept/Aere Site-2026-12-14/codex-1a2b")
        try folder("copies/aere-site-3f2a1b/claude-00ff")
        let bench = try folder("copies/workbench/two-apps/claude-1234")
        try folder("copies/workbench/two-apps/claude-1234/app")
        let mine = try folder("mine")
        try FileManager.default.createSymbolicLink(at: bench.appendingPathComponent("linked"), withDestinationURL: mine)
        try Data("x".utf8).write(to: base.appendingPathComponent("copies/aere-site-3f2a1b/note.txt"))

        let found = await AgentSavedCopies.load()
        XCTAssertEqual(found.first?.title, "Aere Site · codex-1a2b", "kept ones come first")
        XCTAssertEqual(Set(found.map(\.title)), ["Aere Site · codex-1a2b", "aere-site · claude-00ff", "two-apps · app"])
        XCTAssertEqual(found.map(\.place).filter { $0 == .kept }.count, 1)

        // Without folders of its own a test sees nothing: never the ones in the home folder.
        ProjectDeletion.keptRootOverride = nil
        let none = await AgentSavedCopies.load()
        XCTAssertEqual(none, [])
    }

    func testRemovingMovesOnlyThatFolderToTheTrash() async throws {
        try folder("copies/aere-site-3f2a1b/claude-00ff")
        let file = base.appendingPathComponent("copies/aere-site-3f2a1b/claude-00ff/work.txt")
        try Data("work".utf8).write(to: file)
        try folder("copies/aere-site-3f2a1b/claude-beef")
        let found = await AgentSavedCopies.load()
        let copy = try XCTUnwrap(found.first { $0.url.lastPathComponent == "claude-00ff" })
        XCTAssertNil(AgentSavedCopies.use(of: copy))
        try await AgentSavedCopies.remove(copy, asShown: .unknown)
        XCTAssertEqual(try String(contentsOf: trash.appendingPathComponent("claude-00ff/work.txt"), encoding: .utf8), "work")
        let left = await AgentSavedCopies.load()
        XCTAssertEqual(left.map(\.url.lastPathComponent), ["claude-beef"])
        do {
            try await AgentSavedCopies.remove(copy, asShown: .unknown)
            XCTFail("it is gone already")
        } catch { XCTAssertTrue(error is AgentSavedCopies.Refused) }
    }

    func testNothingOutsideTheTwoFoldersIsEverRemoved() async throws {
        let mine = try folder("mine/work")
        let holder = try folder("copies/aere-site-3f2a1b")
        try FileManager.default.createSymbolicLink(at: holder.appendingPathComponent("linked"), withDestinationURL: mine)
        try FileManager.default.createSymbolicLink(at: copies.appendingPathComponent("away"), withDestinationURL: base.appendingPathComponent("mine"))
        for url in [mine, holder, copies, holder.appendingPathComponent("linked"), copies.appendingPathComponent("away/work")] {
            do {
                try await AgentSavedCopies.remove(AgentSavedCopy(url: url, place: .working, project: "x", date: nil), asShown: .unknown)
                XCTFail(url.path)
            } catch { XCTAssertTrue(error is AgentSavedCopies.Refused, url.path) }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: mine.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
    }

    func testTheQuestionSaysWhatIsNotCommitted() {
        let copy = AgentSavedCopy(url: copies.appendingPathComponent("p-000000/claude-1"), place: .working, project: "p", date: nil)
        XCTAssertEqual(AgentSavedCopies.question(copy, contents: .init(isKnown: true, files: 3), hasSavedChat: false),
                       "Remove p · claude-1? 3 files in it aren’t committed and are nowhere else. The folder goes to the Trash.")
        XCTAssertTrue(AgentSavedCopies.question(copy, contents: .unknown, hasSavedChat: false).contains("can’t tell"))
        XCTAssertEqual(AgentSavedCopies.question(copy, contents: .init(isKnown: true), hasSavedChat: true),
                       "Remove p · claude-1? Everything in it is committed. The chat that worked in it can’t go on there. The folder goes to the Trash.")
        XCTAssertEqual(AgentCopyContents(isKnown: true, files: 900, hasMoreFiles: true).line, "More than 900 files not committed")
    }

    // MARK: What is only in the folder (real git projects)

    @discardableResult
    private func git(_ arguments: String..., in folder: URL, fails: Bool = false) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path, "-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if !fails { XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))") }
        return process.terminationStatus
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// A project with one commit and a worktree of it, as Aere makes them.
    private func rig(_ name: String = "claude-00ff") async throws -> (project: URL, copy: AgentSavedCopy) {
        let project = try folder("project")
        if !FileManager.default.fileExists(atPath: project.appendingPathComponent(".git").path) {
            try git("init", "-q", "-b", "main", in: project)
            try write("hello\n", to: project.appendingPathComponent("README.md"))
            try write(".env\nbuild/\n", to: project.appendingPathComponent(".gitignore"))
            try git("add", ".", in: project)
            try git("commit", "-q", "-m", "first", in: project)
        }
        try folder("copies/project-3f2a1b")
        let url = copies.appendingPathComponent("project-3f2a1b/\(name)", isDirectory: true)
        try git("worktree", "add", "-q", "-b", "aere/\(name)", url.path, in: project)
        let found = await AgentSavedCopies.load()
        return (project, try XCTUnwrap(found.first { $0.url.lastPathComponent == name }))
    }

    func testCommittedIsSaidOnlyWhenEveryCheckProvedIt() async throws {
        let (project, copy) = try await rig()
        var found = await AgentCopyContents.check(copy.url)
        XCTAssertTrue(found.isSafe)
        XCTAssertEqual(found.line, "Everything is committed")

        // A new folder isn't one file.
        for name in ["a", "b", "c"] { try write("x", to: copy.url.appendingPathComponent("new/\(name).txt")) }
        found = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(found.files, 3)
        XCTAssertEqual(found.sentences, "3 files in it aren’t committed and are nowhere else.")
        try git("add", ".", in: copy.url)
        try git("commit", "-q", "-m", "more", in: copy.url)
        found = await AgentCopyContents.check(copy.url)
        XCTAssertTrue(found.isSafe, "its commits are on a branch of the project")

        // Files git ignores are in no commit.
        try write("KEY=1", to: copy.url.appendingPathComponent(".env"))
        try write("x", to: copy.url.appendingPathComponent("build/out/app.o"))
        found = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(found.ignored, [".env", "build"])
        XCTAssertFalse(found.isSafe)
        XCTAssertEqual(found.sentences, "It has files git ignores (.env, build), which are in no commit.")
        XCTAssertEqual(found.line, "Everything is committed except files git ignores")

        // The project is gone: git can't answer.
        try FileManager.default.moveItem(at: project, to: base.appendingPathComponent("moved"))
        found = await AgentCopyContents.check(copy.url)
        XCTAssertFalse(found.isKnown)
        XCTAssertTrue(found.sentences.contains("Aere can’t tell"))
    }

    func testCommitsOnNoBranchAndHalfDoneMergesAreSaid() async throws {
        let (project, copy) = try await rig()
        try git("checkout", "-q", "--detach", in: copy.url)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: copy.url)
        var found = await AgentCopyContents.check(copy.url)
        XCTAssertTrue(found.isKnown)
        XCTAssertEqual(found.files, 0)
        XCTAssertTrue(found.isOffBranch)
        XCTAssertFalse(found.sentences.contains("Everything in it is committed"))

        let (_, other) = try await rig("codex-1111")
        try git("checkout", "-q", "-b", "side", in: project)
        try git("commit", "-q", "--allow-empty", "-m", "side", in: project)
        try git("commit", "-q", "--allow-empty", "-m", "mine", in: other.url)
        try git("merge", "-q", "--no-commit", "--no-ff", "side", in: other.url)
        found = await AgentCopyContents.check(other.url)
        XCTAssertTrue(found.isOffBranch, "a merge that isn't finished")
        XCTAssertFalse(found.isSafe)
    }

    func testAProjectOfItsOwnAndAFolderWithoutGitAreNeverCalledCommitted() async throws {
        let own = try folder("copies/project-3f2a1b/claude-own")
        try git("init", "-q", "-b", "main", in: own)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: own)
        var found = await AgentCopyContents.check(own)
        XCTAssertTrue(found.isOwnProject)
        XCTAssertEqual(found.files, 0)
        XCTAssertFalse(found.sentences.contains("Everything in it is committed"))
        XCTAssertTrue(found.sentences.contains("a git project of its own"))

        // One inside a copy: git lists its folder only.
        let (_, copy) = try await rig()
        let inner = copy.url.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main", in: inner)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: inner)
        found = await AgentCopyContents.check(copy.url)
        XCTAssertTrue(found.isOwnProject)

        // The same once it is committed: the copy is clean, and has only a pointer to commits that are nowhere else.
        try git("add", "-A", in: copy.url)
        try git("commit", "-q", "-m", "all of it", in: copy.url)
        found = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(found.files, 0)
        XCTAssertTrue(found.isOwnProject)
        XCTAssertFalse(found.isSafe)
        XCTAssertFalse(found.sentences.contains("Everything in it is committed"))
        // An empty folder is a submodule nobody fetched here: nothing is in it. git never looks at a file there, though.
        try FileManager.default.removeItem(at: inner.appendingPathComponent(".git"))
        found = await AgentCopyContents.check(copy.url)
        XCTAssertTrue(found.isSafe)
        try write("unseen", to: inner.appendingPathComponent("note.txt"))
        found = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(found.files, 0)
        XCTAssertFalse(found.isSafe)

        // A copy whose `.git` file names a git folder inside the copy.
        let hidden = try folder("copies/project-3f2a1b/claude-hidden")
        try git("init", "-q", "-b", "main", "--separate-git-dir", hidden.appendingPathComponent(".real").path, in: hidden)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: hidden)
        found = await AgentCopyContents.check(hidden)
        XCTAssertTrue(found.isOwnProject)

        // The folder around it is a git project with everything committed, as a home folder can be.
        try git("init", "-q", "-b", "main", in: base)
        let plain = try folder("kept/Site-2026-12-14/codex-1")
        try write("*\n", to: base.appendingPathComponent(".git/info/exclude"))
        try write("work", to: plain.appendingPathComponent("work.txt"))
        found = await AgentCopyContents.check(plain)
        XCTAssertEqual(found, .unknown, "git would answer for the folder around it")
    }

    /// `status.showStash` adds a line about the project's stashes, which is no file of the copy and no change to it.
    func testAStashOfTheProjectIsNoChangeInACopy() async throws {
        let (project, copy) = try await rig()
        try git("config", "status.showStash", "true", in: project)
        let before = await AgentCopyContents.check(copy.url)
        try write("later\n", to: project.appendingPathComponent("README.md"))
        try git("stash", in: project)
        let now = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(now.files, 0)
        XCTAssertTrue(now.isSafe)
        XCTAssertEqual(now, before)
    }

    /// Many changed files are counted to the last one.
    func testManyChangedFilesAreAllCounted() async throws {
        let (_, copy) = try await rig()
        let name = String(repeating: "long", count: 40)
        for n in 0..<900 { try write("x", to: copy.url.appendingPathComponent("new/\(name)-\(n).txt")) }
        let found = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(found.files, 900)
        XCTAssertFalse(found.hasMoreFiles)
        XCTAssertTrue(found.isOnlyFiles)
        XCTAssertNil(found.keptBecause)
    }

    /// (Review 5) "More than" only when git wrote more than was read: what it wrote is counted in bytes, as it came.
    func testMoreFilesIsToldFromWhatGitWrote() async throws {
        let (_, copy) = try await rig()
        for n in 0..<40 { try write("x", to: copy.url.appendingPathComponent("new/file-\(n).txt")) }
        let arguments = ["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=none"]
        let wrote = try await AgentWorktrees.gitRun(arguments, in: copy.url, includeErrors: false, limit: 1_048_576).bytes
        defer { AgentCopyContents.testReadLimit = nil }
        // All of it fits, with a few bytes to spare.
        AgentCopyContents.testReadLimit = wrote + 2
        var found = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(found.files, 40)
        XCTAssertFalse(found.hasMoreFiles, "every file was read")
        AgentCopyContents.testReadLimit = wrote
        found = await AgentCopyContents.check(copy.url)
        XCTAssertFalse(found.hasMoreFiles, "every file was read")
        AgentCopyContents.testReadLimit = wrote - 1
        found = await AgentCopyContents.check(copy.url)
        XCTAssertTrue(found.hasMoreFiles, "the last one was cut")
    }

    /// A workbench that stayed for a file beside its (gone) copies is listed; one with only links is not.
    func testAWorkbenchThatStayedForItsFilesIsListed() async throws {
        let bench = try folder("copies/workbench/two-apps/claude-1234")
        try FileManager.default.createSymbolicLink(at: bench.appendingPathComponent("linked"), withDestinationURL: base)
        try write("", to: bench.appendingPathComponent(".DS_Store"))
        var found = await AgentSavedCopies.load()
        XCTAssertEqual(found, [])
        try write("plan", to: bench.appendingPathComponent("plan.txt"))
        found = await AgentSavedCopies.load()
        XCTAssertEqual(found.map(\.title), ["two-apps · claude-1234"])
    }

    /// Files are told apart by what is in them, whatever their names.
    func testAnotherContentIsAChange() async throws {
        let (_, copy) = try await rig()
        let names = ["README.md", "new/ü b\".txt", "new/c.txt"]
        for name in names { try write("first", to: copy.url.appendingPathComponent(name)) }
        try git("mv", ".gitignore", "ignored files", in: copy.url)
        var shown = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(shown.files, 4, "a renamed file is one")
        let same = await AgentCopyContents.check(copy.url)
        XCTAssertEqual(same, shown)
        for name in names + ["ignored files"] {
            try write("other", to: copy.url.appendingPathComponent(name))
            let now = await AgentCopyContents.check(copy.url)
            XCTAssertEqual(now.files, 4)
            XCTAssertNotEqual(now, shown, name)
            shown = now
        }
    }

    func testAFolderThatChangedSinceTheQuestionStays() async throws {
        let (_, copy) = try await rig()
        let shown = await AgentCopyContents.check(copy.url)
        try write("late", to: copy.url.appendingPathComponent("late.txt"))
        do {
            try await AgentSavedCopies.remove(copy, asShown: shown)
            XCTFail("an agent wrote in it meanwhile")
        } catch let changed as AgentSavedCopies.Changed { XCTAssertEqual(changed.now.files, 1) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.url.path))
        let now = await AgentCopyContents.check(copy.url)
        try await AgentSavedCopies.remove(copy, asShown: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("claude-00ff/late.txt").path))
    }

    // MARK: In use

    func testACopyAChatWorksInIsInUse() async throws {
        let (project, copy) = try await rig()
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        var place = AgentChatWorkplace.ownCopy(of: project)
        let starting = AgentPaneChat(choice: choice, workplace: place)
        XCTAssertEqual(AgentSavedCopies.use(of: copy, chats: [starting]), .maybe, "a copy is being made, and this one is new")
        let old = AgentSavedCopy(url: copy.url, place: .working, project: "project", date: Date(timeIntervalSinceNow: -3600))
        XCTAssertNil(AgentSavedCopies.use(of: old, chats: [starting]))
        // (Review) Deleted as it started: Undo brings it back, and the copy being made is still its own.
        AgentChatRemoval.testChatsAside = [starting]
        defer { AgentChatRemoval.testChatsAside = [] }
        XCTAssertEqual(AgentSavedCopies.use(of: copy, chats: []), .maybe)
        XCTAssertNil(AgentSavedCopies.use(of: old, chats: []))
        place.copy = copy.url
        let working = AgentPaneChat(choice: choice, workplace: place)
        XCTAssertEqual(AgentSavedCopies.use(of: old, chats: [working]), .open)
        let here = AgentPaneChat(choice: choice, workplace: .sameFolder(base))
        XCTAssertNil(AgentSavedCopies.use(of: old, chats: [here]), "a folder above all the copies isn't each copy")
        XCTAssertTrue(AgentSavedCopies.Use.maybe.sentence("x").contains("may be using"))
    }
}
