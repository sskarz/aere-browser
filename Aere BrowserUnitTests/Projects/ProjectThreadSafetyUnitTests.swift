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

    /// (Cleanup review) A thread's scratch folder that is still empty (a `.DS_Store` aside) goes when its thread ends
    /// with nothing said; one with files stays, and nothing but a thread's own folder is ever removed.
    func testOnlyAnEmptyThreadScratchFolderIsRemoved() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("scratch-unit-\(UUID().uuidString)", isDirectory: true)
        AereProjects.scratchRootOverride = root
        defer {
            AereProjects.scratchRootOverride = nil
            try? manager.removeItem(at: root)
        }
        let project = AereProject(id: UUID(), profileID: UUID(), name: "Errands", icon: .stamp(.star, .ink), folders: [], coordinator: nil)

        // Named, then made as when its box starts; still empty: removed.
        let named = try XCTUnwrap(AereProjects.threadScratch(for: project, create: false))
        XCTAssertFalse(manager.fileExists(atPath: named.path), "only named")
        XCTAssertTrue(AereProjects.makeThreadScratch(.sameFolder(named)))
        XCTAssertTrue(manager.fileExists(atPath: named.path))
        XCTAssertTrue(AereProjects.removeEmptyThreadScratch(.sameFolder(named)))
        XCTAssertFalse(manager.fileExists(atPath: named.path))
        XCTAssertFalse(AereProjects.removeEmptyThreadScratch(.sameFolder(named)), "already gone")

        // Finder's `.DS_Store` alone doesn't count as work.
        let finder = try XCTUnwrap(AereProjects.threadScratch(for: project))
        try Data().write(to: finder.appendingPathComponent(".DS_Store"))
        XCTAssertTrue(AereProjects.removeEmptyThreadScratch(.sameFolder(finder)))
        XCTAssertFalse(manager.fileExists(atPath: finder.path))

        // A folder with the thread's files stays.
        let used = try XCTUnwrap(AereProjects.threadScratch(for: project))
        try Data("notes".utf8).write(to: used.appendingPathComponent("notes.md"))
        XCTAssertFalse(AereProjects.removeEmptyThreadScratch(.sameFolder(used)))
        XCTAssertTrue(manager.fileExists(atPath: used.appendingPathComponent("notes.md").path))

        // Never the project's own scratch folder, a folder named otherwise, or one outside a project's scratch folder.
        let shared = try XCTUnwrap(AereProjects.scratchFolder(for: project))
        let other = shared.appendingPathComponent("thread-notes", isDirectory: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("thread-abc123", isDirectory: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        XCTAssertFalse(AereProjects.removeEmptyThreadScratch(.sameFolder(other)))
        XCTAssertFalse(AereProjects.removeEmptyThreadScratch(.sameFolder(outside)))
        XCTAssertTrue(manager.fileExists(atPath: other.path))
        XCTAssertTrue(manager.fileExists(atPath: outside.path))
        try manager.removeItem(at: other)
        XCTAssertFalse(AereProjects.removeEmptyThreadScratch(.sameFolder(shared)), "the project's own: not a thread's")
        XCTAssertTrue(manager.fileExists(atPath: shared.path))

        // A link named like a thread's folder is left alone (and what it points to too).
        let target = manager.temporaryDirectory.appendingPathComponent("scratch-target-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: target) }
        let link = shared.appendingPathComponent("thread-0a1b2c", isDirectory: true)
        try manager.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertFalse(AereProjects.removeEmptyThreadScratch(.sameFolder(link)))
        XCTAssertTrue(manager.fileExists(atPath: target.path))

        XCTAssertTrue(AereProjects.isThreadScratchName("thread-0a1b2c"))
        XCTAssertFalse(AereProjects.isThreadScratchName("thread-0A1B2C"))
        XCTAssertFalse(AereProjects.isThreadScratchName("thread-0a1b2"))
        XCTAssertFalse(AereProjects.isThreadScratchName("project-0a1b2c"))
    }

    func testCoordinatorWorkplaceIncludesOtherProjectFolders() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("coord-workplace-\(UUID().uuidString)", isDirectory: true)
        let scratchRoot = root.appendingPathComponent("scratch", isDirectory: true)
        let first = root.appendingPathComponent("first", isDirectory: true)
        let second = root.appendingPathComponent("second", isDirectory: true)
        let third = root.appendingPathComponent("third", isDirectory: true)
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        let symlink = root.appendingPathComponent("first-link", isDirectory: true)
        let prevScratch = AereProjects.scratchRootOverride
        AereProjects.scratchRootOverride = scratchRoot
        defer {
            AereProjects.scratchRootOverride = prevScratch
            try? manager.removeItem(at: root)
        }
        for dir in [first, second, third] { try manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        try manager.createSymbolicLink(at: symlink, withDestinationURL: first)

        // 0 folders -> scratch folder
        let empty = AereProject(id: UUID(), profileID: UUID(), name: "Empty", icon: .stamp(.star, .ink), folders: [], coordinator: nil)
        let emptyPlace = try XCTUnwrap(ProjectCoordinator.workplace(for: empty))
        XCTAssertEqual(emptyPlace.mode, .sameFolder)
        XCTAssertTrue(emptyPlace.workingFolder?.path.hasPrefix(scratchRoot.standardizedFileURL.path) == true)
        XCTAssertEqual(emptyPlace.foldersToTell, [])

        // All missing -> nil
        let gone = AereProject(id: UUID(), profileID: UUID(), name: "Gone", icon: .stamp(.star, .ink),
                               folders: [.init(path: missing.path, mode: .inPlace, isGit: false)], coordinator: nil)
        XCTAssertNil(ProjectCoordinator.workplace(for: gone))

        // 1 folder -> no extra roots
        let one = AereProject(id: UUID(), profileID: UUID(), name: "One", icon: .stamp(.star, .ink),
                              folders: [.init(path: first.path, mode: .inPlace, isGit: false)], coordinator: nil)
        let onePlace = try XCTUnwrap(ProjectCoordinator.workplace(for: one))
        XCTAssertEqual(onePlace.mode, .sameFolder)
        XCTAssertEqual(onePlace.workingFolder?.path, first.standardizedFileURL.path)
        XCTAssertEqual(onePlace.foldersToTell, [])

        // Multiple folders (including missing, duplicate, and symlink to first) -> all unique present folders kept so reopen after reorder keeps current first folder
        let many = AereProject(id: UUID(), profileID: UUID(), name: "Many", icon: .stamp(.star, .ink),
                               folders: [.init(path: missing.path, mode: .inPlace, isGit: false),
                                         .init(path: first.path, mode: .ownCopy, isGit: true),
                                         .init(path: first.path + "/", mode: .ownCopy, isGit: true),
                                         .init(path: symlink.path, mode: .inPlace, isGit: false),
                                         .init(path: second.path, mode: .inPlace, isGit: false),
                                         .init(path: third.path, mode: .ownCopy, isGit: true)], coordinator: nil)
        let manyPlace = try XCTUnwrap(ProjectCoordinator.workplace(for: many))
        XCTAssertEqual(manyPlace.mode, .sameFolder)
        XCTAssertEqual(manyPlace.workingFolder?.path, first.standardizedFileURL.path)
        XCTAssertEqual(manyPlace.foldersToTell.map(\.path), [
            first.standardizedFileURL.path,
            second.standardizedFileURL.path,
            third.standardizedFileURL.path,
        ])
    }

    func testInitialProjectFolderDetectsGitSynchronously() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("init-folder-\(UUID().uuidString)", isDirectory: true)
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let sub = repo.appendingPathComponent("sub", isDirectory: true)
        let worktree = root.appendingPathComponent("worktree", isDirectory: true)
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        let broken = root.appendingPathComponent("broken", isDirectory: true)
        defer { try? manager.removeItem(at: root) }

        try manager.createDirectory(at: repo.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: repo.appendingPathComponent(".git/HEAD"))
        try manager.createDirectory(at: sub, withIntermediateDirectories: true)
        try manager.createDirectory(at: worktree, withIntermediateDirectories: true)
        try Data("gitdir: \(repo.path)/.git/worktrees/wt1\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        try manager.createDirectory(at: plain, withIntermediateDirectories: true)
        try manager.createDirectory(at: broken.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)

        let repoEntry = BrowserWindowController.initialProjectFolder(for: repo)
        XCTAssertTrue(repoEntry.isGit)
        XCTAssertEqual(repoEntry.mode, .ownCopy)

        let subEntry = BrowserWindowController.initialProjectFolder(for: sub)
        XCTAssertTrue(subEntry.isGit)
        XCTAssertEqual(subEntry.mode, .ownCopy)

        let worktreeEntry = BrowserWindowController.initialProjectFolder(for: worktree)
        XCTAssertTrue(worktreeEntry.isGit)
        XCTAssertEqual(worktreeEntry.mode, .ownCopy)

        let plainEntry = BrowserWindowController.initialProjectFolder(for: plain)
        XCTAssertFalse(plainEntry.isGit)
        XCTAssertEqual(plainEntry.mode, .inPlace)

        let brokenEntry = BrowserWindowController.initialProjectFolder(for: broken)
        XCTAssertFalse(brokenEntry.isGit)
        XCTAssertEqual(brokenEntry.mode, .inPlace)
    }

    func testStartThreadCannotDowngradeOwnCopyProject() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("own-copy-lock-\(UUID().uuidString)", isDirectory: true)
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try manager.createDirectory(at: repo, withIntermediateDirectories: true)
        try manager.createDirectory(at: plain, withIntermediateDirectories: true)
        let prevHooks = ProjectMCPTools.threadStartHooksForTests
        let prevChoices = AgentPaneServices.testChoicesOverride
        let prevKinds = ProjectSpaces.availableKinds
        let project = AereProjects.create(
            name: "Isolated",
            icon: .stamp(.star, .ink),
            folders: [.init(path: repo.path, mode: .ownCopy, isGit: true)],
            coordinator: .codex,
            profileID: UUID()
        )
        defer {
            ProjectMCPTools.threadStartHooksForTests = prevHooks
            AgentPaneServices.testChoicesOverride = prevChoices
            ProjectSpaces.availableKinds = prevKinds
            ProjectSpaces.forgetFolderKinds()
            if AereProjects.project(project.id) != nil { AereProjects.delete(project.id) }
            try? manager.removeItem(at: root)
        }

        func runGit(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.currentDirectoryURL = repo
            process.arguments = args
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
        }
        try runGit(["init"])
        try runGit(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "init"])

        // Default (non-UI) call cannot downgrade `.ownCopy` to `.sameFolder`.
        let blocked = await ProjectSpaces.workplaceSaying(for: project, ownCopy: false)
        XCTAssertEqual(blocked.place.mode, .ownCopy)

        // Explicit UI override (`allowFolderOverride: true`) still respects the person's pick.
        let allowed = await ProjectSpaces.workplaceSaying(for: project, ownCopy: false, allowFolderOverride: true)
        XCTAssertEqual(allowed.place.mode, .sameFolder)

        // Upgrading an `.inPlace` git folder to `.ownCopy` remains allowed.
        let inPlaceGit = AereProject(
            id: UUID(), profileID: project.profileID, name: "Upgradeable", icon: .stamp(.star, .ink),
            folders: [.init(path: repo.path, mode: .inPlace, isGit: true)], coordinator: .codex
        )
        let upgraded = await ProjectSpaces.workplaceSaying(for: inPlaceGit, ownCopy: true)
        XCTAssertEqual(upgraded.place.mode, .ownCopy)

        // Multi-folder workbench keeps `.ownCopy` git folders isolated even with `ownCopy: false`.
        let multi = AereProject(
            id: UUID(), profileID: project.profileID, name: "Multi", icon: .stamp(.star, .ink),
            folders: [
                .init(path: repo.path, mode: .ownCopy, isGit: true),
                .init(path: plain.path, mode: .inPlace, isGit: false),
            ],
            coordinator: .codex
        )
        let bench = await ProjectSpaces.workplaceSaying(for: multi, ownCopy: false)
        XCTAssertEqual(bench.place.mode, .workbench)
        XCTAssertEqual(bench.place.parts?.map(\.ownCopy), [true, false])

        // Real `start_thread` MCP dispatch with `workplace: "project_folder"` cannot bypass `.ownCopy`.
        let codex = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        AgentPaneServices.testChoicesOverride = [codex]
        ProjectSpaces.availableKinds = [.codex]
        let coordinator = AgentPaneChat(choice: codex, workplace: .sameFolder(repo), isProjectChat: true)
        coordinator.projectSpaceID = project.id
        coordinator.isCoordinator = true
        var receivedPlace: AgentChatWorkplace?
        ProjectMCPTools.threadStartHooksForTests = (
            start: { choice, place, start in
                receivedPlace = place
                let thread = AgentPaneChat(choice: choice, workplace: place, isProjectChat: true)
                thread.projectSpaceID = start.spaceID
                thread.projectThreadNumber = ProjectSpaces.nextThreadNumber(in: start.spaceID)
                return thread
            },
            close: { _ in }
        )
        let response = await ProjectMCPTools.startThreadTool(
            from: coordinator, in: project.id,
            ["agent": "codex", "task": "Inspect files", "pass_on": "none", "workplace": "project_folder"]
        )
        XCTAssertNil(response["isError"], "expected success, got: \(response)")
        XCTAssertEqual(receivedPlace?.mode, .ownCopy)
        let reply = ((response["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(reply.contains("own copy"), reply)

        // Freshly initialized git repo with NO commits: locked `.ownCopy` refuses instead of falling back to the real checkout.
        let emptyRepo = root.appendingPathComponent("empty-repo", isDirectory: true)
        try manager.createDirectory(at: emptyRepo, withIntermediateDirectories: true)
        let initEmpty = Process()
        initEmpty.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        initEmpty.currentDirectoryURL = emptyRepo
        initEmpty.arguments = ["init"]
        try initEmpty.run()
        initEmpty.waitUntilExit()
        XCTAssertEqual(initEmpty.terminationStatus, 0)

        let emptyProject = AereProjects.create(
            name: "NoCommits",
            icon: .stamp(.star, .ink),
            folders: [.init(path: emptyRepo.path, mode: .ownCopy, isGit: true)],
            coordinator: .codex,
            profileID: project.profileID
        )
        defer { if AereProjects.project(emptyProject.id) != nil { AereProjects.delete(emptyProject.id) } }
        let emptyResolved = await ProjectSpaces.resolveWorkplace(for: emptyProject, ownCopy: false)
        if case .success(let value) = emptyResolved {
            XCTFail("expected refusal for locked no-commit repo, got \(value)")
        }
        let emptySaying = await ProjectSpaces.workplaceSaying(for: emptyProject, ownCopy: false)
        XCTAssertEqual(emptySaying.place.mode, .none, "never fall back to real checkout")
        receivedPlace = nil
        let emptyMCP = await ProjectMCPTools.startThreadTool(
            from: coordinator, in: emptyProject.id,
            ["agent": "codex", "task": "Inspect files", "pass_on": "none", "workplace": "project_folder"]
        )
        XCTAssertEqual(emptyMCP["isError"] as? Bool, true)
        XCTAssertNil(receivedPlace, "thread must not start in the real checkout")

        // Reduced workbench (1 missing + 1 locked no-commit repo) also refuses; explicit override keeps BOTH notices.
        let missing = root.appendingPathComponent("gone", isDirectory: true)
        let reducedLocked = AereProject(
            id: UUID(), profileID: project.profileID, name: "ReducedLocked", icon: .stamp(.star, .ink),
            folders: [
                .init(path: missing.path, mode: .ownCopy, isGit: true),
                .init(path: emptyRepo.path, mode: .ownCopy, isGit: true),
            ],
            coordinator: .codex
        )
        if case .success(let value) = await ProjectSpaces.resolveWorkplace(for: reducedLocked, ownCopy: false) {
            XCTFail("expected refusal for reduced locked workbench, got \(value)")
        }
        let reducedAllowed = await ProjectSpaces.resolveWorkplace(for: reducedLocked, ownCopy: false, allowFolderOverride: true)
        if case .success(let resolved) = reducedAllowed {
            XCTAssertEqual(resolved.place.mode, .sameFolder)
            XCTAssertTrue(resolved.notice?.contains("isn't there any more") == true, resolved.notice ?? "")
        } else {
            XCTFail("expected success when override is explicitly allowed")
        }
        let reducedWithNotice = AereProject(
            id: UUID(), profileID: project.profileID, name: "ReducedNotice", icon: .stamp(.star, .ink),
            folders: [
                .init(path: missing.path, mode: .inPlace, isGit: false),
                .init(path: emptyRepo.path, mode: .inPlace, isGit: true),
            ],
            coordinator: .codex
        )
        let reducedUpgraded = await ProjectSpaces.resolveWorkplace(for: reducedWithNotice, ownCopy: true)
        if case .success(let resolved) = reducedUpgraded {
            XCTAssertEqual(resolved.place.mode, .sameFolder)
            XCTAssertTrue(resolved.notice?.contains("isn't there any more") == true, resolved.notice ?? "")
            XCTAssertTrue(resolved.notice?.contains("no saved versions yet") == true, resolved.notice ?? "")
        } else {
            XCTFail("expected combined fallback notice for non-locked reduced workbench")
        }

        // Workbench with locked `.ownCopy` folder whose stored `isGit` is false refuses instead of linking it.
        let badMetaMulti = AereProject(
            id: UUID(), profileID: project.profileID, name: "BadMeta", icon: .stamp(.star, .ink),
            folders: [
                .init(path: repo.path, mode: .ownCopy, isGit: false),
                .init(path: plain.path, mode: .inPlace, isGit: false),
            ],
            coordinator: .codex
        )
        if case .success(let value) = await ProjectSpaces.resolveWorkplace(for: badMetaMulti, ownCopy: false) {
            XCTFail("expected refusal for locked folder with isGit == false, got \(value)")
        }

        // Workbench materialization fails (never symlinks the real folder) when a locked part cannot be copied,
        // while an optional copy (`requiresOwnCopy` nil) still falls back to a symlink.
        let copiesRoot = root.appendingPathComponent("copies", isDirectory: true)
        let prevRoot = AgentWorktrees.rootOverride
        AgentWorktrees.rootOverride = copiesRoot
        defer { AgentWorktrees.rootOverride = prevRoot }

        let lockedPlace = await ProjectSpaces.resolveWorkplace(for: multi, ownCopy: false)
        if case .success(let resolved) = lockedPlace {
            XCTAssertEqual(resolved.place.parts?.map(\.requiresOwnCopy), [true, nil])
        } else {
            XCTFail("expected locked workbench to succeed when committed repo is present")
        }

        let lockedUnborn = AgentChatWorkplace.workbench([
            .init(folder: emptyRepo.standardizedFileURL, ownCopy: true, requiresOwnCopy: true),
            .init(folder: plain.standardizedFileURL, ownCopy: false),
        ], project: "LockedUnborn")
        do {
            _ = try await AgentWorkbench.make(lockedUnborn, agent: "codex")
            XCTFail("expected AgentWorkbench.make to throw for locked unborn repo")
        } catch let error as AgentWorkbench.RequiredCopyError {
            XCTAssertTrue(error.message.contains("requires its own copy"), error.message)
        }

        let optionalUnborn = AgentChatWorkplace.workbench([
            .init(folder: emptyRepo.standardizedFileURL, ownCopy: true),
            .init(folder: plain.standardizedFileURL, ownCopy: false),
        ], project: "OptionalUnborn")
        let fallbackMade = try await AgentWorkbench.make(optionalUnborn, agent: "codex")
        XCTAssertEqual(fallbackMade.parts?.first?.copyFellBack, true)
        XCTAssertEqual(fallbackMade.parts?.first?.ownCopy, false)
        _ = try? await AgentWorkbench.remove(fallbackMade, discardChanges: true)
    }
}

/// (2026-12-18, thread safety PR 2) How a thread's branch check reads, and what the person's fix request asks.
@MainActor
final class ProjectThreadMergeUnitTests: AereUnitTestCase {
    func testACheckReadsInOneLine() {
        XCTAssertEqual(ProjectThreadMerge.Check(target: "main", ahead: 2, conflicts: []).line, "Merges cleanly into main")
        XCTAssertEqual(ProjectThreadMerge.Check(target: "main", ahead: 1, conflicts: ["a", "b", "c", "d"]).line,
                       "Conflicts with main in a, b, c, …")
        let both = ProjectThreadMerge.Check(target: "dev", ahead: 1, conflicts: [], others: [("t2", ["App.tsx"]), ("t4", ["x", "y"])])
        XCTAssertEqual(both.line, "Merges cleanly into dev; conflicts with t2 in App.tsx, t4 in x, y")
        XCTAssertNotEqual(both, ProjectThreadMerge.Check(target: "dev", ahead: 1, conflicts: []), "a new clash counts as a change")
    }

    func testTheFixRequestNamesTheBranchAndFiles() {
        let source = ProjectThreadMerge.Source(root: URL(fileURLWithPath: "/tmp/recipes"), branch: "aere/claude-3f2a", label: "t2")
        XCTAssertEqual(ProjectThreadMerge.fixRequest(source, target: "main", files: ["README.md"]),
                       "Your branch aere/claude-3f2a conflicts with main in README.md. Merge main into your branch, fix the conflicts, "
                           + "commit, and report when it merges cleanly.")
    }

    func testWorkplaceOfFinishedMultiFolderThreadMarksWorkbenchRemake() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("workbench-reopen-\(UUID().uuidString)", isDirectory: true)
        let copies = base.appendingPathComponent("copies", isDirectory: true)
        let folderA = base.appendingPathComponent("alpha", isDirectory: true)
        let folderB = base.appendingPathComponent("beta", isDirectory: true)
        let folderC = base.appendingPathComponent("gamma", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderC, withIntermediateDirectories: true)
        let previousOverride = AgentWorktrees.rootOverride
        AgentWorktrees.rootOverride = copies
        defer {
            AgentWorktrees.rootOverride = previousOverride
            try? FileManager.default.removeItem(at: base)
        }

        let removedBench = AgentWorkbench.root
            .appendingPathComponent("multi-proj", isDirectory: true)
            .appendingPathComponent("codex-abcd", isDirectory: true)
        let savedLayout = [
            AgentChatWorkplace.Part(folder: folderA, ownCopy: true),
            AgentChatWorkplace.Part(folder: folderB, ownCopy: false),
        ]
        // Even if the project later adds folderC and flips folderA to in-place, the thread must keep its saved layout.
        let mutatedProject = AereProject(
            profileID: UUID(),
            name: "Multi Proj",
            icon: .stamp(.star, .ink),
            folders: [
                AereProject.Folder(path: folderA.path, mode: .inPlace, isGit: true),
                AereProject.Folder(path: folderB.path, mode: .inPlace, isGit: false),
                AereProject.Folder(path: folderC.path, mode: .inPlace, isGit: false),
            ],
            coordinator: .codex
        )
        let record = ProjectChatRecord(
            key: UUID(),
            projectID: mutatedProject.id,
            role: .thread,
            kind: .codex,
            sessionID: "s-multi",
            cwd: removedBench.path,
            resolved: true,
            realFolders: [folderA, folderB],
            workbenchLayout: savedLayout,
            updatedAt: Date()
        )

        let place = AgentPaneController.workplace(ofThread: record)
        XCTAssertEqual(place.mode, .workbench)
        XCTAssertEqual(place.remakeWorkbenchAt?.standardizedFileURL, removedBench.standardizedFileURL)
        XCTAssertTrue(place.needsWorkbench)
        XCTAssertEqual(place.parts?.map(\.folder.standardizedFileURL), [folderA.standardizedFileURL, folderB.standardizedFileURL])
        XCTAssertEqual(place.parts?.map(\.ownCopy), [true, false])

        // Actually recreate a saved link-only workbench at the exact original path.
        let linkOnlyRecord = ProjectChatRecord(
            key: UUID(),
            projectID: mutatedProject.id,
            role: .thread,
            kind: .codex,
            sessionID: "s-links",
            cwd: removedBench.path,
            resolved: true,
            realFolders: [folderA, folderB],
            workbenchLayout: [
                AgentChatWorkplace.Part(folder: folderA, ownCopy: false),
                AgentChatWorkplace.Part(folder: folderB, ownCopy: false),
            ],
            updatedAt: Date()
        )
        let linkPlace = AgentPaneController.workplace(ofThread: linkOnlyRecord)
        let recreated = try await AgentWorkbench.make(linkPlace, agent: "Codex")
        XCTAssertEqual(recreated.workbench?.standardizedFileURL, removedBench.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: removedBench.path))
        XCTAssertEqual(recreated.parts?.count, 2)
        _ = try await AgentWorkbench.remove(recreated, discardChanges: true)

        // Legacy records without workbenchLayout return .none explicitly instead of guessing from project.folders.
        let legacyRecord = ProjectChatRecord(
            key: UUID(),
            projectID: mutatedProject.id,
            role: .thread,
            kind: .codex,
            sessionID: "s-legacy",
            cwd: removedBench.path,
            resolved: true,
            realFolders: [folderA, folderB],
            workbenchLayout: nil,
            updatedAt: Date()
        )
        XCTAssertEqual(AgentPaneController.workplace(ofThread: legacyRecord).mode, .none)
    }

    func testRebuiltNestedGitFolderWorktreePreservesOriginalEntryName() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("workbench-nested-\(UUID().uuidString)", isDirectory: true)
        let copies = base.appendingPathComponent("copies", isDirectory: true)
        let repo = base.appendingPathComponent("monorepo", isDirectory: true)
        let nested = repo.appendingPathComponent("packages/app", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let previousOverride = AgentWorktrees.rootOverride
        AgentWorktrees.rootOverride = copies
        defer {
            AgentWorktrees.rootOverride = previousOverride
            try? FileManager.default.removeItem(at: base)
        }

        func runGit(_ args: [String], in dir: URL) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = args
            process.currentDirectoryURL = dir
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
        }
        try runGit(["init"], in: repo)
        try runGit(["config", "user.name", "Test"], in: repo)
        try runGit(["config", "user.email", "test@example.com"], in: repo)
        try "hello\n".write(to: nested.appendingPathComponent("index.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repo)
        try runGit(["commit", "-m", "init"], in: repo)

        let initial = AgentChatWorkplace.workbench([AgentChatWorkplace.Part(folder: nested, ownCopy: true)], project: "Mono")
        let made = try await AgentWorkbench.make(initial, agent: "Codex")
        let originalBench = try XCTUnwrap(made.workbench)
        let originalPart = try XCTUnwrap(made.parts?.first)
        XCTAssertEqual(originalPart.entryName, "app")
        XCTAssertEqual(originalPart.entry?.lastPathComponent, "app")
        XCTAssertEqual(originalPart.subpath, "packages/app")
        _ = try await AgentWorkbench.remove(made, discardChanges: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalBench.path))

        // Persist the stripped layout exactly as ProjectCoordinator.saveNow does (Git root + subpath + entryName).
        let savedLayout = [
            AgentChatWorkplace.Part(
                folder: originalPart.folder.standardizedFileURL,
                ownCopy: originalPart.ownCopy,
                entryName: originalPart.entryName ?? originalPart.entry?.lastPathComponent,
                subpath: originalPart.subpath,
                copyFellBack: originalPart.copyFellBack
            ),
        ]
        let record = ProjectChatRecord(
            key: UUID(),
            projectID: UUID(),
            role: .thread,
            kind: .codex,
            sessionID: "s-nested",
            cwd: originalBench.path,
            resolved: true,
            workbenchLayout: savedLayout,
            updatedAt: Date()
        )
        let place = AgentPaneController.workplace(ofThread: record)
        let rebuilt = try await AgentWorkbench.make(place, agent: "Codex")
        let rebuiltPart = try XCTUnwrap(rebuilt.parts?.first)
        XCTAssertEqual(rebuilt.workbench?.standardizedFileURL, originalBench.standardizedFileURL)
        XCTAssertEqual(rebuiltPart.entry?.lastPathComponent, "app", "must reuse nested folder entry name, not Git root 'monorepo'")
        XCTAssertEqual(rebuiltPart.subpath, "packages/app")
        _ = try? await AgentWorkbench.remove(rebuilt, discardChanges: true)
    }
}
