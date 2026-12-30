@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Managing things, part 5; review) What becomes of a copy when its chat ends or its project is deleted: never gone while a
/// deleted chat could come back to it, never with commits or files the person wasn't told of. Real git projects, in a
/// temporary folder of the test's own.
@MainActor
final class AgentCopyEndUnitTests: AereUnitTestCase {
    private var base: URL!
    private var project: URL { base.appendingPathComponent("project", isDirectory: true) }
    private let fm = FileManager.default

    override func setUp() async throws {
        try await super.setUp()
        // (A check that ends an async test early can leave the run waiting; a failure here should say so instead.)
        continueAfterFailure = true
        base = fm.temporaryDirectory.appendingPathComponent("aere-copy-end-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        AgentChatRemoval.resetForTests()
        ProjectDeletion.resetForTests()
        AgentWorktrees.rootOverride = base.appendingPathComponent("copies", isDirectory: true)
        ProjectDeletion.keptRootOverride = base.appendingPathComponent("kept", isDirectory: true)
        ProjectChatStore.folderOverride = base.appendingPathComponent("chats", isDirectory: true)
        ProjectInbox.folderOverride = base.appendingPathComponent("chats/inbox", isDirectory: true)
        try git("init", "-q", "-b", "main", in: project)
        try write("hello\n", to: project.appendingPathComponent("README.md"))
        try git("add", ".", in: project)
        try git("commit", "-q", "-m", "first", in: project)
    }

    override func tearDown() async throws {
        AgentChatRemoval.resetForTests()
        ProjectDeletion.resetForTests()
        for project in projects where AereProjects.project(project) != nil { AereProjects.delete(project) }
        ProjectChatStore.flushNow()
        ProjectInbox.flushNow()
        ProjectChatStore.folderOverride = nil
        ProjectInbox.folderOverride = nil
        AgentWorktrees.rootOverride = nil
        try? fm.removeItem(at: base)
        try await super.tearDown()
    }

    private var projects: [UUID] = []

    @discardableResult
    private func git(_ arguments: String..., in folder: URL) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path, "-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let said = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
        return String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func makeCopy() async throws -> (place: AgentChatWorkplace, url: URL) {
        let place = try await AgentWorktrees.makeCopy(of: project, agent: "Codex")
        return (place, try XCTUnwrap(place.copy))
    }

    private func chat(in place: AgentChatWorkplace) -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: place)
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    // MARK: What a folder is

    /// (Hand check of PR 364) Git couldn't read the project while macOS asked about the Documents folder.
    func testAProjectGitCantReadIsNoPlainFolder() async throws {
        let inside = project.appendingPathComponent("app", isDirectory: true)
        try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        let good = await AgentWorktrees.kind(of: inside)
        guard case .project(let root) = good else { return XCTFail("\(good)") }
        XCTAssertEqual(root.resolvingSymlinksInPath(), project.resolvingSymlinksInPath())

        try fm.moveItem(at: project.appendingPathComponent(".git"), to: base.appendingPathComponent("away"))
        try fm.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let plain = await AgentWorktrees.kind(of: inside)
        XCTAssertEqual(plain, .plainFolder, "an empty .git is none")
        try fm.removeItem(at: project.appendingPathComponent(".git"))

        try write("gitdir: /nowhere\n", to: project.appendingPathComponent(".git"))
        let link = base.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: inside)
        let unread = await AgentWorktrees.kind(of: link)
        guard case .project(let top) = unread else { return XCTFail("\(unread)") }
        XCTAssertEqual(top.resolvingSymlinksInPath(), project.resolvingSymlinksInPath())
        do {
            _ = try await AgentWorktrees.makeCopy(of: top, agent: "Codex")
            XCTFail("a copy of what git can't read")
        } catch AgentWorktrees.Failure.git(_) {
            // Not `noCommits`, which sends the person to the real folder.
        }
    }

    // MARK: A chat that can still come back

    /// Two chats share a copy (Switch agent). One is deleted, the other closes while Undo shows.
    func testACopyADeletedChatCanComeBackToStaysUntilItsUndoIsOver() async throws {
        let (place, copy) = try await makeCopy()
        let closed = chat(in: place), deleted = chat(in: place)
        AgentChatRemoval.testChatsAside = [deleted]
        XCTAssertEqual(AgentFolderUse.need(of: copy, besides: closed), .undo)
        var outcome = await AgentCopyEnd.end(place, of: closed, ask: nil)
        XCTAssertEqual(outcome, .kept(.needed(asked: false)))
        XCTAssertTrue(exists(copy))

        // With changes in it nobody is even asked.
        try write("work", to: copy.appendingPathComponent("new.txt"))
        outcome = await AgentCopyEnd.end(place, of: closed, ask: { _ in XCTFail("asked"); return true })
        XCTAssertEqual(outcome, .kept(.needed(asked: false)))
        XCTAssertTrue(exists(copy))

        // The Undo is over: the deleted chat's own end takes it.
        try fm.removeItem(at: copy.appendingPathComponent("new.txt"))
        AgentChatRemoval.testChatsAside = []
        outcome = await AgentCopyEnd.end(place, of: deleted, ask: nil)
        XCTAssertEqual(outcome, .removed(branches: []))
        XCTAssertFalse(exists(copy))
    }

    /// "Delete the Copy" is pressed when another chat needs it again, or when the copy isn't as the question said.
    func testTheAnswerCountsOnlyForWhatWasAsked() async throws {
        let (place, copy) = try await makeCopy()
        try write("work", to: copy.appendingPathComponent("new.txt"))
        let closed = chat(in: place), other = chat(in: place)
        var outcome = await AgentCopyEnd.end(place, of: closed, ask: { _ in
            AgentChatRemoval.testChatsAside = [other]
            return true
        })
        XCTAssertEqual(outcome, .kept(.needed(asked: true)))
        XCTAssertTrue(AgentCopyEnd.notice(outcome, place)?.text.hasPrefix("Another chat needs the chat's copy, so it's kept in") ?? false)
        XCTAssertTrue(exists(copy))

        AgentChatRemoval.testChatsAside = []
        let file = copy.appendingPathComponent("new.txt")
        outcome = await AgentCopyEnd.end(place, of: closed, ask: { _ in
            try? self.write("more work", to: file)
            return true
        })
        XCTAssertEqual(outcome, .kept(.changedSince))
        XCTAssertTrue(exists(file))
        var asked = ""
        outcome = await AgentCopyEnd.end(place, of: closed, ask: { asked = $0; return false })
        XCTAssertEqual(outcome, .kept(.answer))
        XCTAssertTrue(asked.contains("1 file in it isn’t committed and is nowhere else."), asked)
        XCTAssertNil(AgentCopyEnd.notice(outcome, place))
        outcome = await AgentCopyEnd.end(place, of: closed, ask: { _ in true })
        XCTAssertEqual(outcome, .removed(branches: []))
        XCTAssertFalse(exists(copy))
    }

    // MARK: Commits

    /// Commits made on no branch would go with the copy.
    func testCommitsOnNoBranchKeepTheCopy() async throws {
        let (place, copy) = try await makeCopy()
        try git("checkout", "-q", "--detach", in: copy)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: copy)
        let commit = try git("rev-parse", "HEAD", in: copy)
        let removed = try await AgentWorktrees.removeCopy(place, discardChanges: false)
        XCTAssertFalse(removed)
        XCTAssertTrue(exists(copy))
        let outcome = await AgentCopyEnd.end(place, of: nil, ask: nil)
        XCTAssertEqual(outcome, .kept(.offBranch))
        let said = try XCTUnwrap(AgentCopyEnd.notice(outcome, place)?.text)
        XCTAssertTrue(said.contains("isn't on a branch") && !said.contains("commits are kept"), said)
        XCTAssertEqual(try git("rev-parse", "HEAD", in: copy), commit)

        // Asked: the question says it. A merge that isn't finished counts as well.
        var asked = ""
        _ = await AgentCopyEnd.end(place, of: nil, ask: { asked = $0; return false })
        XCTAssertTrue(asked.contains("It isn’t on a branch") && !asked.contains("on the branch aere/"), asked)
        try git("checkout", "-q", try XCTUnwrap(place.branch), in: copy)
        try git("merge", "-q", "--no-commit", "--no-ff", commit, in: copy)
        let state = await AgentWorktrees.state(of: place)
        XCTAssertTrue(state.isOffBranch)
    }

    /// Somebody took the copy's folder away: the commits made in it are only on its branch.
    func testABranchWithCommitsOutlivesItsCopy() async throws {
        for hasCommit in [true, false] {
            let (place, copy) = try await makeCopy()
            if hasCommit { try git("commit", "-q", "--allow-empty", "-m", "only here", in: copy) }
            try FileManager.default.removeItem(at: copy)
            _ = try await AgentWorktrees.removeCopy(place, discardChanges: false)
            let left = try git("branch", "--list", try XCTUnwrap(place.branch), in: try XCTUnwrap(place.folder))
            XCTAssertEqual(left.isEmpty, !hasCommit, left)
        }
    }

    /// The branch that is named is the one that has the commits.
    func testTheBranchWithTheCommitsIsNamed() async throws {
        let (place, copy) = try await makeCopy()
        try git("checkout", "-q", "-b", "feature", in: copy)
        try git("commit", "-q", "--allow-empty", "-m", "mine", in: copy)
        let outcome = await AgentCopyEnd.end(place, of: nil, ask: nil)
        XCTAssertEqual(outcome, .removed(branches: [], others: ["feature"]))
        // (Not "the chat's commits": the branch may have had them before.)
        XCTAssertEqual(AgentCopyEnd.notice(outcome, place)?.text,
                       "The chat's copy was on the branch feature, which stays as it is in project.")
        XCTAssertFalse(exists(copy))
        XCTAssertEqual(try git("log", "-1", "--format=%s", "feature", in: project), "mine")
    }

    // MARK: Deleting a project

    /// A project whose one thread worked in a copy with one new folder in it, its sheet, and the copy.
    private func deletedThreadsCopy(files: [String] = ["a", "b"]) async throws -> (project: UUID, copy: URL, sheet: ProjectDeletion.Summary) {
        let (_, copy) = try await makeCopy()
        for name in files { try write("one", to: copy.appendingPathComponent("new/\(name).txt")) }
        let made = AereProjects.create(name: "Site", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]),
                                       folders: [.init(path: project.path, mode: .ownCopy, isGit: true)], coordinator: nil, profileID: UUID())
        projects.append(made.id)
        ProjectChatStore.save(ProjectChatRecord(key: UUID(), projectID: made.id, role: .thread, kind: .codex, sessionID: "s", cwd: copy.path,
                                                number: 1, updatedAt: Date()))
        let sheet = await ProjectDeletion.summary(of: made.id)
        return (made.id, copy, try XCTUnwrap(sheet))
    }

    private func finish(_ project: UUID) async {
        ProjectDeletion.finish(project)
        await settled()
    }

    private func finishThread(_ key: UUID) async {
        ProjectDeletion.finishThread(key)
        await settled()
    }

    private func settled() async {
        let done = await waitUntil(timeout: 10, pollIntervalMilliseconds: 20) { !ProjectDeletion.isSettling }
        XCTAssertTrue(done, "the delete settles")
    }

    func testACopyNotKeptGoesWhenItIsAsTheSheetShowedIt() async throws {
        let (project, copy, sheet) = try await deletedThreadsCopy()
        XCTAssertEqual(sheet.copies.map(\.files), [2], "a new folder isn't one file")
        XCTAssertTrue(ProjectDeletion.begin(sheet, keepCopies: false, in: nil))
        await finish(project)
        XCTAssertFalse(exists(copy))
        XCTAssertNil(ProjectDeletion.keptPlaces[copy.path])
        XCTAssertEqual(ProjectDeletion.lastKept, [], "nothing to say")
    }

    /// A project with a submodule nobody fetched: an ordinary copy of it goes as any other, with files in it or clean.
    func testAnUnfetchedSubmoduleKeepsNothing() async throws {
        let head = try git("rev-parse", "HEAD", in: project)
        try git("update-index", "--add", "--cacheinfo", "160000,\(head),lib", in: project)
        try git("commit", "-q", "-m", "a submodule", in: project)
        let (place, clean) = try await makeCopy()
        let outcome = await AgentCopyEnd.end(place, of: nil, ask: nil)
        XCTAssertEqual(outcome, .removed(branches: []))
        XCTAssertFalse(exists(clean))

        let (project, copy, sheet) = try await deletedThreadsCopy()
        XCTAssertEqual(sheet.copies.first?.line.hasSuffix(" · 2 files"), true)
        XCTAssertTrue(ProjectDeletion.begin(sheet, keepCopies: false, in: nil))
        await finish(project)
        XCTAssertFalse(exists(copy))
        XCTAssertEqual(ProjectDeletion.lastKept, [])
    }

    /// Copies that stay although nobody was told of them: each is said, with the reason.
    func testACopyThatStaysUnsaidIsSaid() async throws {
        // Clean when the thread was deleted, changed since (a thread's copies are always kept).
        var (_, copy, _) = try await deletedThreadsCopy(files: [])
        var key = try XCTUnwrap(ProjectChatStore.records.values.first { $0.cwd == copy.path }?.key)
        XCTAssertTrue(ProjectDeletion.beginThread(key, copies: [], in: nil))
        try write("late", to: copy.appendingPathComponent("late.txt"))
        await finishThread(key)
        XCTAssertEqual(ProjectDeletion.lastKept.map(\.because), ["has changes that aren't committed"])
        XCTAssertEqual(ProjectDeletion.lastKept.map(\.url), [ProjectDeletion.keptPlaces[copy.path]])

        // No changed file, but commits on no branch.
        (_, copy, _) = try await deletedThreadsCopy(files: [])
        try git("checkout", "-q", "--detach", in: copy)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: copy)
        key = try XCTUnwrap(ProjectChatStore.records.values.first { $0.cwd == copy.path }?.key)
        XCTAssertTrue(ProjectDeletion.beginThread(key, copies: [], in: nil))
        await finishThread(key)
        XCTAssertEqual(ProjectDeletion.lastKept.map(\.because), ["isn't on a branch, or a merge or rebase in it isn't finished"])
        XCTAssertTrue(exists(copy))

        // git can't read it.
        (_, copy, _) = try await deletedThreadsCopy(files: [])
        key = try XCTUnwrap(ProjectChatStore.records.values.first { $0.cwd == copy.path }?.key)
        XCTAssertTrue(ProjectDeletion.beginThread(key, copies: [], in: nil))
        try write("gitdir: /nowhere\n", to: copy.appendingPathComponent(".git"))
        await finishThread(key)
        XCTAssertEqual(ProjectDeletion.lastKept, [.init(url: copy, because: "can't be read by git", isProblem: true)])
        XCTAssertTrue(exists(copy))
    }

    // MARK: A workbench

    /// Two copies and a link in one folder, as a thread of a project with several folders has it.
    private func makeBench() async throws -> (place: AgentChatWorkplace, url: URL) {
        let other = base.appendingPathComponent("other", isDirectory: true), plain = base.appendingPathComponent("plain", isDirectory: true)
        if !exists(other) {
            try write("x", to: plain.appendingPathComponent("mine.txt"))
            try git("clone", "-q", project.path, other.path, in: base)
        }
        var place = AgentChatWorkplace(mode: .workbench)
        place.projectName = "Site"
        place.parts = [.init(folder: project, ownCopy: true), .init(folder: other, ownCopy: true), .init(folder: plain, ownCopy: false)]
        place = try await AgentWorkbench.make(place, agent: "Codex")
        return (place, try XCTUnwrap(place.workbench))
    }

    /// (Review 5) A workbench of links only (plain folders).
    private func makeLinksBench() async throws -> (place: AgentChatWorkplace, url: URL, plain: URL) {
        let plain = base.appendingPathComponent("plain", isDirectory: true), notes = base.appendingPathComponent("notes", isDirectory: true)
        try write("x", to: plain.appendingPathComponent("mine.txt"))
        try write("y", to: notes.appendingPathComponent("todo.txt"))
        var place = AgentChatWorkplace(mode: .workbench)
        place.projectName = "Site"
        place.parts = [.init(folder: plain, ownCopy: false), .init(folder: notes, ownCopy: false)]
        place = try await AgentWorkbench.make(place, agent: "Codex")
        return (place, try XCTUnwrap(place.workbench), plain)
    }

    /// A file an agent left beside links only: the question speaks of that file, not of a copy, and says the linked
    /// folders stay; deleting takes only the links and the file.
    func testAFileLeftBesideLinksOnlyIsAskedAboutAsAFile() async throws {
        let (place, bench, plain) = try await makeLinksBench()
        try write("plan", to: bench.appendingPathComponent("plan.md"))
        var asked = ""
        let outcome = await AgentCopyEnd.end(place, of: nil, ask: { asked = $0; return true })
        XCTAssertEqual(asked, "It worked in a folder with links to plain and notes. It left plan.md there, which is nowhere else. "
                       + "Keep that folder to look at it later, or delete it. Your folders stay as they are.")
        XCTAssertFalse(asked.contains("copy"), asked)
        XCTAssertEqual(outcome, .removed(branches: []))
        XCTAssertFalse(exists(bench))
        XCTAssertTrue(exists(plain.appendingPathComponent("mine.txt")), "only the link went")
        XCTAssertTrue(exists(base.appendingPathComponent("notes/todo.txt")), "only the link went")
    }

    func testTheQuestionsTitleAndButtonsFitWhatWouldGo() async throws {
        let (place, bench, _) = try await makeLinksBench()
        try write("plan", to: bench.appendingPathComponent("plan.md"))
        var words = AgentCopyEnd.questionWords(place)
        XCTAssertEqual([words.title, words.keep, words.delete], ["Keep the file this chat left?", "Keep the File", "Delete the File"])
        try write("more", to: bench.appendingPathComponent("notes.md"))
        words = AgentCopyEnd.questionWords(place)
        XCTAssertEqual([words.title, words.keep, words.delete], ["Keep the files this chat left?", "Keep the Files", "Delete the Files"])
        let copy = try await makeCopy()
        words = AgentCopyEnd.questionWords(copy.place)
        XCTAssertEqual([words.title, words.keep, words.delete], ["Keep this chat's copy?", "Keep the Copy", "Delete the Copy"])
    }

    /// The agent's own settings (Claude Code's `.claude/settings.local.json`) aren't the person's: nobody is asked, and
    /// they go with the workbench. Anything else in that folder is asked about.
    func testAnAgentsOwnSettingsAtTheWorkbenchAreNotAskedAbout() async throws {
        let (place, bench, plain) = try await makeLinksBench()
        try write("{}", to: bench.appendingPathComponent(".claude/settings.local.json"))
        try write("{}", to: plain.appendingPathComponent(".claude/settings.local.json"))
        XCTAssertEqual(AgentWorkbench.looseFiles(in: place), [])
        var outcome = await AgentCopyEnd.end(place, of: nil, ask: { _ in XCTFail("nothing of the person's is there"); return false })
        XCTAssertEqual(outcome, .removed(branches: []))
        XCTAssertFalse(exists(bench))
        XCTAssertTrue(exists(plain.appendingPathComponent(".claude/settings.local.json")), "the linked folder's own stays")

        let again = try await makeLinksBench()
        try write("{}", to: again.url.appendingPathComponent(".claude/settings.local.json"))
        try write("my command", to: again.url.appendingPathComponent(".claude/commands/ship.md"))
        XCTAssertEqual(AgentWorkbench.looseFiles(in: again.place).map(\.lastPathComponent), [".claude"])
        outcome = await AgentCopyEnd.end(again.place, of: nil, ask: nil)
        XCTAssertEqual(outcome, .kept(.looseFiles))
        XCTAssertTrue(exists(again.url.appendingPathComponent(".claude/commands/ship.md")))
    }

    /// Something that came in while it was removed: the notice doesn't speak of copies a workbench of links never had.
    func testALeftFolderNoticeSpeaksOfNoCopy() async throws {
        let (place, _, _) = try await makeLinksBench()
        let text = try XCTUnwrap(AgentCopyEnd.notice(.kept(.leftFolder), place)?.text)
        let words = try XCTUnwrap(text.components(separatedBy: " kept in ").first)
        XCTAssertEqual(words, "Something came into the thread's folder while it was removed, so the folder is")
        XCTAssertFalse(words.contains("cop"), text)
    }

    func testAWorkbenchWithNothingInItGoesAndItsBranchesAreNamed() async throws {
        let (place, bench) = try await makeBench()
        try git("commit", "-q", "--allow-empty", "-m", "mine", in: bench.appendingPathComponent("project"))
        let outcome = await AgentCopyEnd.end(place, of: nil, ask: nil)
        let branch = try XCTUnwrap(place.parts?.first?.branch)
        XCTAssertEqual(outcome, .removed(branches: [branch]))
        XCTAssertEqual(AgentCopyEnd.notice(outcome, place)?.text, "The thread's commits are kept on the branch \(branch).")
        XCTAssertFalse(exists(bench))
        XCTAssertTrue(exists(base.appendingPathComponent("plain/mine.txt")), "only the link went")
    }

    /// A file beside the copies: nothing goes before the person was asked, and the question names it.
    func testALooseFileKeepsTheWholeWorkbench() async throws {
        let (place, bench) = try await makeBench()
        let plan = bench.appendingPathComponent("plan.txt")
        try write("plan", to: plan)
        var outcome = await AgentCopyEnd.end(place, of: nil, ask: nil)
        XCTAssertEqual(outcome, .kept(.looseFiles))
        XCTAssertTrue(AgentCopyEnd.notice(outcome, place)?.text.contains("has files that are nowhere else") ?? false)
        for name in ["project/README.md", "other/README.md", "plain/mine.txt"] { XCTAssertTrue(exists(bench.appendingPathComponent(name)), name) }

        var asked = ""
        outcome = await AgentCopyEnd.end(place, of: nil, ask: {
            asked = $0
            try? self.write("another plan", to: plan)
            return true
        })
        XCTAssertTrue(asked.contains("Beside its copies it has plan.txt, which is nowhere else."), asked)
        XCTAssertTrue(asked.hasPrefix("It worked in its own copy of project and other."), asked)
        XCTAssertTrue(asked.contains("delete them and those files with everything in them. The folders it only linked to stay as they are."), asked)
        XCTAssertEqual(AgentCopyEnd.questionWords(place).delete, "Delete the Copies")
        XCTAssertEqual(outcome, .kept(.changedSince))
        XCTAssertTrue(exists(bench.appendingPathComponent("project/README.md")))
        outcome = await AgentCopyEnd.end(place, of: nil, ask: { _ in true })
        XCTAssertEqual(outcome, .removed(branches: []))
        XCTAssertFalse(exists(bench))
        XCTAssertTrue(exists(base.appendingPathComponent("plain/mine.txt")))
    }

    /// A closed thread was deleted: while its Undo shows, the workbench it would come back to stays, its copies and one that has
    /// only links.
    func testAClosedThreadsWorkbenchStaysForItsUndo() async throws {
        let (place, bench) = try await makeBench()
        let links = base.appendingPathComponent("copies/workbench/site/claude-0001", isDirectory: true)
        try fm.createDirectory(at: links, withIntermediateDirectories: true)
        let (project, _, _) = try await deletedThreadsCopy()
        for folder in [bench, links] {
            let key = UUID()
            ProjectChatStore.save(ProjectChatRecord(key: key, projectID: project, role: .thread, kind: .codex, sessionID: "b", cwd: folder.path,
                                                    number: 2, updatedAt: Date()))
            XCTAssertNil(AgentFolderUse.need(of: folder))
            XCTAssertTrue(ProjectDeletion.beginThread(key, in: nil))
            XCTAssertEqual(AgentFolderUse.need(of: folder), .undo)
            XCTAssertEqual(AgentFolderUse.need(of: folder.appendingPathComponent("project", isDirectory: true)), .undo, "a copy in it too")
            if folder == bench {
                let outcome = await AgentCopyEnd.end(place, of: nil, ask: nil)
                XCTAssertEqual(outcome, .kept(.needed(asked: false)))
                XCTAssertTrue(exists(bench.appendingPathComponent("project/README.md")))
            }
            XCTAssertTrue(ProjectDeletion.undoThread(key))
        }
    }

    /// The same number of files isn't the same work: it is kept, whatever the box said.
    func testACopyThatChangedSinceTheSheetIsKept() async throws {
        let changes: [(String, (URL) throws -> Void)] = [
            ("another file in a new folder", { try self.write("late", to: $0.appendingPathComponent("new/c.txt")) }),
            ("other words, as long as before", { try self.write("two", to: $0.appendingPathComponent("new/a.txt")) }),
            ("one file for another", {
                try self.fm.removeItem(at: $0.appendingPathComponent("new/a.txt"))
                try self.write("one", to: $0.appendingPathComponent("new/d.txt"))
            }),
            ("a commit", {
                try self.git("commit", "-q", "--allow-empty", "-m", "late", in: $0)
            }),
        ]
        for (what, change) in changes {
            let (project, copy, sheet) = try await deletedThreadsCopy()
            XCTAssertTrue(ProjectDeletion.begin(sheet, keepCopies: false, in: nil))
            try change(copy)
            await finish(project)
            let kept = try XCTUnwrap(ProjectDeletion.keptPlaces[copy.path], what)
            XCTAssertTrue(exists(kept.appendingPathComponent("new/b.txt")), what)
            XCTAssertEqual(ProjectDeletion.lastKept, [.init(url: kept, because: "changed after you were asked")], what)
        }
    }

    /// The sheet counts files: commits that would go with the copy weren't shown, so it is kept.
    func testACopyWithCommitsOnNoBranchIsKeptWhateverTheBoxSaid() async throws {
        let (project, copy, _) = try await deletedThreadsCopy()
        try git("checkout", "-q", "--detach", in: copy)
        try git("commit", "-q", "--allow-empty", "-m", "only here", in: copy)
        let sheet = await ProjectDeletion.summary(of: project)
        XCTAssertTrue(ProjectDeletion.begin(try XCTUnwrap(sheet), keepCopies: false, in: nil))
        await finish(project)
        let kept = try XCTUnwrap(ProjectDeletion.keptPlaces[copy.path])
        XCTAssertEqual(try git("log", "-1", "--format=%s", in: kept), "only here")
        XCTAssertEqual(ProjectDeletion.lastKept.map(\.url), [kept])
        XCTAssertEqual(ProjectDeletion.keptLine(ProjectDeletion.lastKept), "A thread's copy isn't on a branch, or a merge or rebase in it "
                       + "isn't finished, so it's kept in \(kept.path).")
        XCTAssertEqual(sheet?.copies.first?.line.hasSuffix(" · 2 files · always kept"), true, "the sheet doesn't promise its delete")
        XCTAssertNil(ProjectDeletion.keptLine([]))
    }

    /// (Review 5) The rest are in Saved copies, under More on the AI Agents page.
    func testTheKeptLineSaysWhereTheRestAre() {
        let one = ProjectDeletion.KeptCopy(url: URL(fileURLWithPath: "/tmp/a"), because: "has changes that aren't committed")
        XCTAssertEqual(ProjectDeletion.keptLine([one, one]), "A thread's copy has changes that aren't committed, so it's kept in /tmp/a. "
                       + "1 more is kept too: see Settings ▸ AI Agents ▸ More ▸ Saved copies.")
    }

    /// A chat that was deleted alone works in the same copy: its Undo outlives the project's.
    func testAProjectsDeleteLeavesACopyADeletedChatCanComeBackTo() async throws {
        for keeps in [true, false] {
            let (project, copy, sheet) = try await deletedThreadsCopy()
            var place = AgentChatWorkplace.ownCopy(of: self.project)
            place.copy = copy
            XCTAssertTrue(ProjectDeletion.begin(sheet, keepCopies: keeps, in: nil))
            AgentChatRemoval.testChatsAside = [chat(in: place)]
            await finish(project)
            XCTAssertTrue(exists(copy.appendingPathComponent("new/a.txt")), "it stays where the chat left it")
            AgentChatRemoval.testChatsAside = []
        }
    }
}
