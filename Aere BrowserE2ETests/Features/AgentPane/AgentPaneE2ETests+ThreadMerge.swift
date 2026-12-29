@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-18, thread "Keep project threads from overwriting each other", PR 2) What Aere notices while a project's
/// threads work, and how their work comes back: a file two threads in one folder both changed, a thread that changed the
/// real folder instead of its copy (`ProjectThreadEdits`), whether a thread's branch merges, Bring In, and asking a thread
/// to fix its conflicts (`ProjectThreadMerge`).
extension AgentPaneE2ETests {
    /// An edit step of `thread` on `path`, started and then finished, as an agent reports it.
    private func edit(_ thread: AgentPaneChat, _ path: URL, id: String) {
        thread.handle(.toolCall(AgentChatToolCall(id: id, title: "Edit \(path.lastPathComponent)", kind: "edit", status: .inProgress,
                                                  paths: [path.path])))
        thread.handle(.toolCallUpdate(AgentChatToolCall(id: id, title: "", kind: "", status: .completed)))
    }

    private func useTestCopies() {
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
    }

    private func commit(_ text: String, to file: String, in folder: URL, message: String) throws {
        try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], in: folder)
        _ = try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", message], in: folder)
    }

    func testAFileTwoThreadsInOneFolderChangedIsSaid() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("merge-overlap")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)
        for task in ["Restyle the header", "Fix the header's links"] {
            let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": task])
            XCTAssertFalse(started.isError, started.text)
        }
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 2 }
        let one = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id)), two = try XCTUnwrap(ProjectSpaces.thread("t2", in: space.id))
        let folder = try XCTUnwrap(one.workplace.folder)
        XCTAssertEqual(two.workplace.folder, folder, "both work right in the folder")
        let header = folder.appendingPathComponent("Header.tsx")

        // One thread alone: listed, nothing to warn about. A step that failed changed nothing.
        edit(one, header, id: "a1")
        one.handle(.toolCall(AgentChatToolCall(id: "a2", title: "Edit Footer.tsx", kind: "edit", status: .failed,
                                               paths: [folder.appendingPathComponent("Footer.tsx").path])))
        XCTAssertNil(ProjectThreadEdits.alert(of: one.projectKey))
        XCTAssertEqual(ProjectThreadEdits.changedFiles(of: one), ["Header.tsx"])

        // The other changes the same file: both rows say it, and the coordinator is told once.
        edit(two, header, id: "b1")
        XCTAssertEqual(ProjectThreadEdits.alert(of: two.projectKey), "Also changed by t1: Header.tsx")
        XCTAssertEqual(ProjectThreadEdits.alert(of: one.projectKey), "Also changed by t2: Header.tsx")
        let rows = ProjectThreadsModel.build(for: space.id, shown: nil).rows
        XCTAssertTrue(rows.first { $0.threadID == "t1" }?.line.hasPrefix("Also changed by t2: Header.tsx") == true,
                      rows.map(\.line).joined(separator: "\n"))
        edit(two, header, id: "b2")
        let notes = ProjectInbox.waitingNotes(in: space.id).filter { $0.contains("changed a file t1 also changed") }
        XCTAssertEqual(notes.count, 1, ProjectInbox.waitingNotes(in: space.id).joined(separator: "\n"))
        XCTAssertTrue(notes.first?.contains("Header.tsx") == true)
        let listed = await projectCall(mcp, "list_threads")
        XCTAssertTrue(listed.text.contains("changed Header.tsx"), listed.text)
        XCTAssertTrue(listed.text.contains("Also changed by t1: Header.tsx"), listed.text)
    }

    func testAThreadThatChangesTheRealFolderInsteadOfItsCopyIsSaid() async throws {
        _ = paneRig()
        useTestCopies()
        let git = try makeGitProject("merge-outside")
        let (controller, _, space, _) = try coordinatorProject("merge-outside-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "task": "Fix the README"])
        XCTAssertFalse(started.isError, started.text)
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 20) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        let copy = try XCTUnwrap(thread.workplace.copy)

        // In its copy: as it should be.
        edit(thread, copy.appendingPathComponent("README.md"), id: "c1")
        XCTAssertNil(ProjectThreadEdits.alert(of: thread.projectKey))
        XCTAssertEqual(ProjectThreadEdits.changedFiles(of: thread), ["README.md"])

        // The real folder, by its full path: said on its row and to the coordinator.
        edit(thread, git.appendingPathComponent("README.md"), id: "c2")
        XCTAssertEqual(ProjectThreadEdits.alert(of: thread.projectKey), "Changed the real folder, not its copy: README.md")
        let row = ProjectThreadsModel.build(for: space.id, shown: nil).rows.first { $0.threadID == "t1" }
        XCTAssertTrue(row?.line.hasPrefix("Changed the real folder, not its copy: README.md") == true, row?.line ?? "no row")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("changed the project's real folder instead of its own copy") },
                      ProjectInbox.waitingNotes(in: space.id).joined(separator: "\n"))
    }

    /// (2026-12-29) What the check of its branch finds reaches the coordinator with the thread's report, in one message.
    func testAReportAndTheCheckOfItsBranchGoTogether() async throws {
        _ = paneRig()
        useTestCopies()
        let git = try makeGitProject("merge-together")
        let (controller, _, space, _) = try coordinatorProject("merge-together-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "task": "Add a licence"])
        XCTAssertFalse(started.isError, started.text)
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 20) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        _ = await waitUntil(timeout: 5) { !ProjectInbox.waitingNotes(in: space.id).isEmpty }
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id), "the end of its first turn")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        func told() -> [String] {
            coordinator.entries.compactMap { entry in
                if entry.from == AgentPaneChat.aereNoteSource, case .user(let text, _) = entry.kind { text } else { nil }
            }
        }
        let before = told().count

        try commit("MIT\n", to: "LICENSE", in: try XCTUnwrap(thread.workplace.copy), message: "Add a licence")
        ProjectInbox.batchDelay = .zero
        ProjectInbox.holdRecheck = .milliseconds(20)
        let report = await projectCall(try projectMCP(thread), "report", ["text": "Licence added and committed."])
        XCTAssertFalse(report.isError, report.text)
        _ = await waitUntil(timeout: 15) { told().count > before && coordinator.phase == .ready }
        XCTAssertEqual(told().count, before + 1)
        XCTAssertTrue(told().last?.contains("Licence added and committed.") == true, "\(told())")
        XCTAssertTrue(told().last?.contains("Merges cleanly into main") == true, "\(told())")
    }

    /// (2026-12-29, review) With a tag of its name git calls the folder's branch "heads/main"; the check still finds it.
    func testATagNamedLikeTheBranchDoesNotHideTheCheck() async throws {
        _ = paneRig()
        useTestCopies()
        let folder = try makeGitProject("merge-tag")
        let branch = try git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try git(["tag", branch], in: folder)
        let (controller, _, space, _) = try coordinatorProject("merge-tag-coord")
        paneMakeProject(controller, space.id, folder: folder, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "task": "Add a file"])
        XCTAssertFalse(started.isError, started.text)
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 15) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        try commit("New\n", to: "New.txt", in: try XCTUnwrap(thread.workplace.copy), message: "Add a file")
        await ProjectThreadMerge.recheck(thread)
        let check = try XCTUnwrap(ProjectThreadMerge.check(of: thread.projectKey))
        XCTAssertEqual(check.ahead, 1)
        XCTAssertTrue(check.conflicts.isEmpty, check.line)
    }

    /// (2026-12-29, review) Many threads that all add to one file: each report changes what is said about every other branch. The
    /// coordinator hears every report, and once about each branch.
    func testManyBranchesThatClashLeaveEveryReportInTheNotes() async throws {
        _ = paneRig()
        useTestCopies()
        AgentRunSlots.shared.kernelLevelOverride = { .normal }
        let many = 12
        let git = try makeGitProject("merge-many")
        let (controller, _, space, _) = try coordinatorProject("merge-many-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)
        for number in 1...many {
            let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "title": "Part \(number)", "task": "Add a line"])
            XCTAssertFalse(started.isError, started.text)
        }
        let threads = ProjectSpaces.threads(in: space.id)
        let allThere = await waitUntil(timeout: 60) { threads.allSatisfy { $0.workplace.copy != nil && $0.session != nil && $0.phase == .ready } }
        XCTAssertTrue(allThere)
        for (index, thread) in threads.enumerated() {
            try commit("Line of \(index + 1)\n", to: "LESSONS", in: try XCTUnwrap(thread.workplace.copy), message: "Add a line")
        }
        for (index, thread) in threads.enumerated() {
            let report = await projectCall(try projectMCP(thread), "report", ["text": "Added line \(index + 1)."])
            XCTAssertFalse(report.isError, report.text)
        }
        let allChecked = await waitUntil(timeout: 60) { threads.allSatisfy { ProjectThreadMerge.check(of: $0.projectKey)?.others.count == many - 1 } }
        XCTAssertTrue(allChecked, "\(threads.map { ProjectThreadMerge.check(of: $0.projectKey)?.others.count ?? -1 })")
        let notes = ProjectInbox.waitingNotes(in: space.id)
        XCTAssertEqual((1...many).filter { number in !notes.contains { $0.contains("Added line \(number).") } }, [], "every report")
        XCTAssertEqual(notes.filter { $0.contains(" has its branch ") }.count, many, "each branch once")
        let line = try XCTUnwrap(ProjectThreadMerge.check(of: threads[0].projectKey)).line
        XCTAssertTrue(line.hasSuffix(" and 5 more threads"), line)
    }

    func testAThreadsBranchIsCheckedAndBroughtIn() async throws {
        _ = paneRig()
        useTestCopies()
        let git = try makeGitProject("merge-bring")
        // Bring In's merge commit is made with the repo's own identity (a test Mac may have none).
        _ = try self.git(["config", "user.name", "Test"], in: git)
        _ = try self.git(["config", "user.email", "test@example.com"], in: git)
        let (controller, _, space, _) = try coordinatorProject("merge-bring-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)
        let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Add a licence"])
        XCTAssertFalse(started.isError, started.text)
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        _ = await waitUntil(timeout: 20) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        let copy = try XCTUnwrap(thread.workplace.copy)
        XCTAssertNil(controller.threadRowMenu(.live(thread.projectKey))?.item(withIdentifier: "aere.menu.thread.bringIn"),
                     "nothing to bring in before it reports")

        try commit("MIT\n", to: "LICENSE", in: copy, message: "Add a licence")
        let report = await projectCall(try projectMCP(thread), "report", ["text": "Licence added and committed."])
        XCTAssertFalse(report.isError, report.text)
        _ = await waitUntil(timeout: 15) { ProjectThreadMerge.check(of: thread.projectKey) != nil }
        let check = try XCTUnwrap(ProjectThreadMerge.check(of: thread.projectKey))
        XCTAssertEqual(check.line, "Merges cleanly into main")
        XCTAssertEqual(check.ahead, 1)
        let listed = await projectCall(mcp, "list_threads")
        XCTAssertTrue(listed.text.contains("Merges cleanly into main"), listed.text)
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("Merges cleanly into main") },
                      ProjectInbox.waitingNotes(in: space.id).joined(separator: "\n"))

        // Bring In… asks, then merges into the folder's branch; nothing is pushed.
        let menu = try XCTUnwrap(controller.threadRowMenu(.live(thread.projectKey)))
        let bring = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.thread.bringIn"))
        menu.performActionForItem(at: menu.index(of: bring))
        _ = await waitUntil(timeout: 10) { ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Bring t1's work into main?") == true }
        let ask = try XCTUnwrap(ItemDeleteConfirm.last)
        XCTAssertTrue(ask.questionLabel.stringValue.contains("(1 commit)"), ask.questionLabel.stringValue)
        ask.confirm()
        _ = await waitUntil(timeout: 15) { FileManager.default.fileExists(atPath: git.appendingPathComponent("LICENSE").path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: git.appendingPathComponent("LICENSE").path), "merged into the real folder")
        XCTAssertTrue(try self.git(["log", "-1", "--format=%s"], in: git).hasPrefix("Bring in t1's work from aere/"))
        _ = await waitUntil(timeout: 5) { controller.rootView.pageNotice.message?.hasPrefix("Brought t1's 1 commit into main") == true }
        XCTAssertTrue(controller.rootView.pageNotice.message?.hasPrefix("Brought t1's 1 commit into main") == true,
                      controller.rootView.pageNotice.message ?? "no notice")
        XCTAssertNil(ProjectThreadMerge.check(of: thread.projectKey), "nothing left to bring in")
    }

    /// (iPhone, 2026-12-25) The same from a phone's menu: only into the branch its person was shown, and never over what is in the folder.
    func testAThreadIsBroughtInFromAfar() async throws {
        _ = paneRig()
        useTestCopies()
        let git = try makeGitProject("merge-afar")
        _ = try self.git(["config", "user.name", "Test"], in: git)
        _ = try self.git(["config", "user.email", "test@example.com"], in: git)
        let (controller, _, space, _) = try coordinatorProject("merge-afar-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        _ = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "task": "Shorten the README"])
        let thread = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id)), key = thread.projectKey
        _ = await waitUntil(timeout: 20) { thread.workplace.copy != nil && thread.session != nil && thread.phase == .ready }
        func offer() -> RemoteMerge? { RemoteHostChats.projects().projects.first { $0.id == space.id }?.threads.first { $0.id == key }?.merge }
        /// With what the phone shows, or showed.
        func bringIn(_ shown: RemoteMerge? = nil) async -> String? {
            let shown = shown ?? offer()
            return await RemoteHostEdits.make(.bringIn(into: "main", commit: shown?.commit ?? "HEAD"), in: key)
        }
        XCTAssertNil(offer())
        let early = await bringIn()
        XCTAssertNotNil(early, "nothing to bring in before it reports")

        let copy = try XCTUnwrap(thread.workplace.copy), readme = git.appendingPathComponent("README.md")
        try commit("# Short\n", to: "README.md", in: copy, message: "Shorten")
        _ = await projectCall(try projectMCP(thread), "report", ["text": "Shortened."])
        _ = await waitUntil(timeout: 15) { offer() != nil }
        let tip = try self.git(["rev-parse", "HEAD"], in: copy).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(offer(), RemoteMerge(into: "main", commits: 1, commit: tip))

        let before = try String(contentsOf: readme, encoding: .utf8)
        try "Not committed\n".write(to: readme, atomically: true, encoding: .utf8)
        let dirty = await bringIn()
        XCTAssertTrue(dirty?.contains("uncommitted changes") == true, dirty ?? "done")
        XCTAssertEqual(try String(contentsOf: readme, encoding: .utf8), "Not committed\n")
        try before.write(to: readme, atomically: true, encoding: .utf8)

        // The thread went on since the phone showed it: only what was shown would do.
        let shown = offer()
        try commit("# Shorter\n", to: "README.md", in: copy, message: "Shorter")
        let more = await bringIn(shown)
        XCTAssertTrue(more?.contains("went on working") == true, more ?? "done")
        XCTAssertEqual(try String(contentsOf: readme, encoding: .utf8), before)
        _ = await waitUntil(timeout: 10) { offer()?.commits == 2 }
        XCTAssertEqual(offer()?.commits, 2, "looked at again")

        // The folder went to another branch since the phone showed "main".
        _ = try self.git(["checkout", "-qb", "other"], in: git)
        let elsewhere = await bringIn()
        XCTAssertTrue(elsewhere?.contains("isn't on main any more") == true, elsewhere ?? "done")
        XCTAssertEqual(try String(contentsOf: readme, encoding: .utf8), before)
        _ = await waitUntil(timeout: 10) { offer()?.into == "other" }
        XCTAssertEqual(offer()?.into, "other", "looked at again")
        _ = try self.git(["checkout", "-q", "main"], in: git)

        // The folder's own README changed: the phone gets the words to ask the thread with, and nothing is merged.
        try commit("# Main's own\n", to: "README.md", in: git, message: "Main's README")
        let clash = await bringIn()
        XCTAssertTrue(clash?.contains("README.md") == true, clash ?? "done")
        _ = await waitUntil(timeout: 10) { offer()?.asks != nil }
        XCTAssertTrue(offer()?.asks?.contains("Merge main into your branch") == true)
        XCTAssertEqual(try String(contentsOf: readme, encoding: .utf8), "# Main's own\n")

        // Fixed there: brought in, and the offer goes.
        _ = try self.git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "merge", "-q", "-X", "ours", "-m", "Merge main", "main"], in: copy)
        _ = await projectCall(try projectMCP(thread), "report", ["text": "Fixed."])
        _ = await waitUntil(timeout: 15) { offer() != nil && offer()?.asks == nil }
        // Pressed on two phones at once: one merge, and nothing is broken off.
        let press = RemoteChatEdit.bringIn(into: "main", commit: try XCTUnwrap(offer()).commit)
        async let first = RemoteHostEdits.make(press, in: key), second = RemoteHostEdits.make(press, in: key)
        let both = await [first, second]
        XCTAssertEqual(both.count { $0 == nil }, 1, "\(both)")
        XCTAssertEqual(try String(contentsOf: readme, encoding: .utf8), "# Shorter\n")
        XCTAssertNil(offer())
        let coordinators = await RemoteHostEdits.make(.bringIn(into: "main", commit: tip), in: coordinator.projectKey)
        XCTAssertNotNil(coordinators)
    }

    /// (Review, 2026-12-25) Git replaces a file that it ignores without a word, and deletes it when the merge then fails.
    func testAFileGitDoesNotKeepIsNeverReplacedByAMerge() async throws {
        let git = try makeGitProject("merge-ignored"), files = FileManager.default
        _ = try self.git(["config", "user.name", "Test"], in: git)
        _ = try self.git(["config", "user.email", "test@example.com"], in: git)
        try commit(".env\nbuild\n", to: ".gitignore", in: git, message: "Ignore")
        try commit("old", to: "Notes.txt", in: git, message: "Notes")
        let main = try self.git(["rev-parse", "--abbrev-ref", "HEAD"], in: git).trimmingCharacters(in: .whitespacesAndNewlines)
        func branch(_ name: String, _ changes: () throws -> Void) throws -> ProjectThreadMerge.Source {
            _ = try self.git(["checkout", "-qb", name, main], in: git)
            try changes()
            _ = try self.git(["add", "-Af", "."], in: git)
            _ = try self.git(["commit", "-qm", name], in: git)
            _ = try self.git(["checkout", "-q", main], in: git)
            return ProjectThreadMerge.Source(root: git, branch: name, label: "t1")
        }
        func write(_ text: String, _ name: String) throws { try text.write(to: git.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        func read(_ name: String) -> String? { try? String(contentsOf: git.appendingPathComponent(name), encoding: .utf8) }
        let keys = try branch("aere/keys") { try write("theirs", ".env") }
        let folder = try branch("aere/folder") {
            try files.createDirectory(at: git.appendingPathComponent("build"), withIntermediateDirectories: true)
            try write("theirs", "build/out.txt")
        }
        // "Notes.txt" by another name, that the disk takes for the same.
        let renamed = try branch("aere/renamed") { _ = try self.git(["mv", "-f", "Notes.txt", "notes.txt"], in: git) }
        let head = try self.git(["rev-parse", "HEAD"], in: git)

        // With a hook that refuses every merge too.
        let hook = git.appendingPathComponent(".git/hooks/pre-merge-commit")
        try files.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        for hasHook in [true, false] {
            if hasHook {
                try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            } else { try files.removeItem(at: hook) }
            try write("mine", ".env")
            let result = await ProjectThreadMerge.bringIn(keys)
            XCTAssertEqual(result, .failed("it would replace .env, which git doesn't keep"))
            XCTAssertEqual(read(".env"), "mine")
            // A file where a folder has to be.
            try write("mine", "build")
            let blocked = await ProjectThreadMerge.bringIn(folder)
            XCTAssertEqual(blocked, .failed("it would replace build, which git doesn't keep"))
            XCTAssertEqual(read("build"), "mine")
        }
        XCTAssertEqual(try self.git(["rev-parse", "HEAD"], in: git), head)

        let again = await ProjectThreadMerge.bringIn(renamed)
        XCTAssertEqual(again, .broughtIn(commits: 1, target: main))
        try files.removeItem(at: git.appendingPathComponent(".env"))
        let done = await ProjectThreadMerge.bringIn(keys)
        XCTAssertEqual(done, .broughtIn(commits: 1, target: main))
        XCTAssertEqual(read(".env"), "theirs")
    }

    func testConflictsAreSaidAndTheThreadIsAskedToFixThem() async throws {
        _ = paneRig()
        useTestCopies()
        let git = try makeGitProject("merge-conflict")
        let (controller, _, space, _) = try coordinatorProject("merge-conflict-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)
        for task in ["Rewrite the README", "Shorten the README"] {
            let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": task])
            XCTAssertFalse(started.isError, started.text)
        }
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 2 }
        let one = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id)), two = try XCTUnwrap(ProjectSpaces.thread("t2", in: space.id))
        _ = await waitUntil(timeout: 30) { [one, two].allSatisfy { $0.workplace.copy != nil && $0.session != nil && $0.phase == .ready } }
        try commit("# Rewritten\n", to: "README.md", in: try XCTUnwrap(one.workplace.copy), message: "Rewrite")
        try commit("# Short\n", to: "README.md", in: try XCTUnwrap(two.workplace.copy), message: "Shorten")

        // t1 merges into main, but not beside t2.
        _ = await projectCall(try projectMCP(one), "report", ["text": "Rewritten."])
        _ = await waitUntil(timeout: 15) { ProjectThreadMerge.check(of: one.projectKey) != nil }
        XCTAssertEqual(ProjectThreadMerge.check(of: one.projectKey)?.line, "Merges cleanly into main; conflicts with t2 in README.md")
        // (Play-test, PR 235) t2, which hasn't reported, is checked again too: its line names the clash with t1 at once.
        _ = await waitUntil(timeout: 15) { ProjectThreadMerge.check(of: two.projectKey) != nil }
        XCTAssertEqual(ProjectThreadMerge.check(of: two.projectKey)?.line, "Merges cleanly into main; conflicts with t1 in README.md")

        // main moved on in the real folder: t2 conflicts with it too.
        try commit("# Main's own\n", to: "README.md", in: git, message: "Main's README")
        _ = await projectCall(try projectMCP(two), "report", ["text": "Shortened."])
        _ = await waitUntil(timeout: 15) { ProjectThreadMerge.check(of: two.projectKey)?.conflicts.isEmpty == false }
        let check = try XCTUnwrap(ProjectThreadMerge.check(of: two.projectKey))
        XCTAssertEqual(check.line, "Conflicts with main in README.md; conflicts with t1 in README.md")
        let row = ProjectThreadsModel.build(for: space.id, shown: nil).rows.first { $0.threadID == "t2" }
        XCTAssertTrue(row?.line.hasPrefix("Conflicts with main in README.md") == true, row?.line ?? "no row")

        // No Bring In: the menu asks the thread to fix them, in words the person sends.
        let menu = try XCTUnwrap(controller.threadRowMenu(.live(two.projectKey)))
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.thread.bringIn"))
        let fix = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.thread.fixConflicts"))
        XCTAssertEqual(fix.title, "Ask t2 to Fix Conflicts")
        let prompts = two.entries.count
        menu.performActionForItem(at: menu.index(of: fix))
        let wanted = "Merge main into your branch, fix the conflicts, commit, and report when it merges cleanly."
        _ = await waitUntil(timeout: 8) {
            controller.agentPaneController.threadPane?.view?.composer.string.contains(wanted) == true || two.draftToRestore?.text.contains(wanted) == true
        }
        let box = controller.agentPaneController.threadPane?.view?.composer.string ?? two.draftToRestore?.text ?? ""
        XCTAssertTrue(box.contains("conflicts with main in README.md"), box)
        XCTAssertEqual(two.entries.count, prompts, "Aere sends nothing itself")

        // The real folder was never touched by a check.
        XCTAssertEqual(try self.git(["status", "--porcelain", "--untracked-files=no"], in: git), "")
    }

    func testMergedThreadBranchesAreTidiedAtLaunch() async throws {
        _ = paneRig()
        let git = try makeGitProject("merge-tidy")
        let (controller, _, space, _) = try coordinatorProject("merge-tidy-coord")
        paneMakeProject(controller, space.id, folder: git, ownCopy: true)
        _ = try self.git(["branch", "aere/claude-0001"], in: git)  // merged (no commits of its own)
        _ = try self.git(["checkout", "-qb", "aere/codex-0002"], in: git)
        try commit("wip\n", to: "wip.txt", in: git, message: "Not merged")
        _ = try self.git(["checkout", "-q", "main"], in: git)
        _ = try self.git(["branch", "feature/mine"], in: git)  // the person's own: never touched

        let removed = await ProjectThreadMerge.tidyMergedBranches(in: [git])
        XCTAssertEqual(removed, ["aere/claude-0001"])
        let branches = try self.git(["branch", "--format=%(refname:short)"], in: git)
        XCTAssertFalse(branches.contains("aere/claude-0001"))
        XCTAssertTrue(branches.contains("aere/codex-0002"), "work not merged stays")
        XCTAssertTrue(branches.contains("feature/mine"))
    }
}
