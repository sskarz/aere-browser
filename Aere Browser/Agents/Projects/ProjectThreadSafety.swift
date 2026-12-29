//
//  ProjectThreadSafety.swift
//  Aere Browser
//
//  (2026-12-18, thread "Keep project threads from overwriting each other", PR 1) What keeps a project's threads from
//  overwriting or losing each other's work, beyond their own copies (`AgentWorktrees`). All of it is Aere's own text and
//  Aere's own tools: nothing changes how a harness works.
//    • Shared folders. A thread that works right in a folder (a plain folder, "Work right in it", a project with no
//      commits yet) shares it with the coordinator and every other such thread: `start_thread` and `list_threads` say
//      with whom ("shared with t1"), so the coordinator gives each thread its own files.
//    • Its own copy, said. A thread's role line names its copy and the folder it stands for, so a task that names a
//      file in the real folder is done in the copy.
//    • Stale start. A thread's copy starts from the project's last commit: `start_thread` says when the real folder has
//      uncommitted changes the copy won't have.
//    • Done means committed. `report` with `done: true` from a copy with uncommitted changes is accepted as a report but
//      not as done, once: the thread is asked to commit first (a second done goes through; the copy is then kept).
//      A thread whose copy holds uncommitted work says so on its row and in `list_threads`.
//    • Scratch. In a project with no folder, each thread works in a scratch folder of its own (`threadScratch`).
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectThreadSafety {
    // MARK: Shared folders

    /// The folders `place` works right in (none for its own copy): the folder itself, or a workbench's linked folders.
    nonisolated static func directFolders(of place: AgentChatWorkplace) -> [URL] {
        switch place.mode {
        case .sameFolder: return place.folder.map { [$0.standardizedFileURL] } ?? []
        case .workbench: return (place.parts ?? []).filter { !$0.ownCopy }.map { $0.folder.standardizedFileURL }
        case .ownCopy, .none: return []
        }
    }

    /// Whether two folders overlap (the same folder, or one inside the other).
    nonisolated static func overlaps(_ a: URL, _ b: URL) -> Bool {
        let a = a.standardizedFileURL, b = b.standardizedFileURL
        // (Perf, n8) The same path is the same folder: no need to ask the disk about symlinks.
        if a.path == b.path { return true }
        return overlaps(resolved: a.resolvingSymlinksInPath().path, b.resolvingSymlinksInPath().path)
    }

    /// `overlaps` for two paths already standardized and with their symlinks resolved.
    private nonisolated static func overlaps(resolved one: String, _ two: String) -> Bool {
        one == two || one.hasPrefix(two + "/") || two.hasPrefix(one + "/")
    }

    /// Who else works right in one of `place`'s folders in project `space`: thread ids ("t1"), and "you" when the
    /// coordinator does (`forCoordinator`) or "the coordinator" (for a thread's own line). `except`: the chat itself.
    static func sharers(of place: AgentChatWorkplace, in space: UUID, except chat: AgentPaneChat?,
                        coordinatorWord: String = "the coordinator") -> [String] {
        // A thread's own scratch folder (inside the coordinator's) is its own.
        let mine = directFolders(of: place).filter { !AereProjects.isThreadScratch($0) }
        guard !mine.isEmpty else { return [] }
        // (Perf, n8) `place`'s folders are resolved once, not once for every folder of every other chat.
        let minePaths = mine.map { folder -> (path: String, resolved: String) in
            let standard = folder.standardizedFileURL
            return (standard.path, standard.resolvingSymlinksInPath().path)
        }
        func shares(_ other: AgentChatWorkplace) -> Bool {
            directFolders(of: other).contains { theirs in
                let standard = theirs.standardizedFileURL
                if minePaths.contains(where: { $0.path == standard.path }) { return true }
                let resolved = standard.resolvingSymlinksInPath().path
                return minePaths.contains { overlaps(resolved: $0.resolved, resolved) }
            }
        }
        var names = ProjectSpaces.activeThreads(in: space)
            .filter { $0 !== chat && shares($0.workplace) }
            .compactMap { ProjectSpaces.threadID(of: $0) }
        if let coordinator = ProjectSpaces.coordinator(in: space), coordinator !== chat, shares(coordinator.workplace) {
            names.append(coordinatorWord)
        }
        return names
    }

    /// "t1, t2 and you"; of many only the first ("t1, t2, t3, t4, t5, t6 and 12 more").
    nonisolated static func list(_ names: [String]) -> String {
        guard names.count <= 8 else { return names.prefix(6).joined(separator: ", ") + " and \(names.count - 6) more" }
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    /// What `start_thread` adds when the new thread shares a folder (nil: it doesn't).
    static func sharedSentence(for place: AgentChatWorkplace, in space: UUID, thread: AgentPaneChat) -> String? {
        let names = sharers(of: place, in: space, except: thread, coordinatorWord: "you")
        guard !names.isEmpty, let folder = directFolders(of: place).first else { return nil }
        let short = ProjectSpaces.shortPath(folder)
        if names == ["you"] {
            return "It works right in \(short), as you do, so you can overwrite each other's files: leave the files of its task to it."
        }
        return "It works right in \(short), as \(list(names)) \(names.count == 1 ? "does" : "do"), so they can overwrite each "
            + "other's files: give each thread its own files."
    }

    /// list_threads' " (shared with t1)" after a thread's place (empty: it shares nothing).
    static func sharedSuffix(of chat: AgentPaneChat, in space: UUID, forCoordinator: Bool) -> String {
        let names = sharers(of: chat.workplace, in: space, except: chat, coordinatorWord: forCoordinator ? "you" : "the coordinator")
        return names.isEmpty ? "" : " (shared with \(list(names)))"
    }

    // MARK: The thread's own role line

    /// One sentence after the thread's role (MCP instructions): where it works and what that means. Nil: nowhere to say.
    static func placeSentence(of chat: AgentPaneChat) -> String? {
        let place = chat.workplace
        switch place.mode {
        case .ownCopy:
            guard let copy = place.copy, let folder = place.folder else { return nil }
            let branch = place.branch.map { " on branch \($0)" } ?? ""
            return "You work in your own copy of \(folder.path) at \(copy.path)\(branch): when your task names a file in "
                + "\(folder.path), change the same file in your copy, and commit your work there before you report done."
        case .workbench:
            guard let bench = place.workbench else { return nil }
            return "You work in your own workbench \(bench.path), with an entry for each of the project's folders: when your "
                + "task names a file in one of those folders, change it through its entry, and commit the work in each copy "
                + "before you report done."
        case .sameFolder:
            guard let folder = place.folder, let space = chat.projectSpaceID else { return nil }
            if AereProjects.isThreadScratch(folder) {
                return "You work in a scratch folder of your own, \(folder.path)."
            }
            let others = sharers(of: place, in: space, except: chat)
            let shared = others.isEmpty ? "other agents of this project may change it too" : "\(list(others)) also work\(others.count == 1 ? "s" : "") there"
            return "You work right in \(folder.path), and \(shared): change only the files your task is about."
        case .none:
            return nil
        }
    }

    // MARK: Uncommitted changes in the real folder (a copy's stale start)

    /// For a thread that gets its own copies: the real folders with uncommitted changes those copies won't have, as one
    /// sentence for the coordinator, and a short one for the person (nil: none, or nothing to copy).
    static func staleStart(for place: AgentChatWorkplace) async -> (forAgent: String, forPerson: String)? {
        let roots: [URL] = switch place.mode {
        case .ownCopy: place.folder.map { [$0] } ?? []
        case .workbench: (place.parts ?? []).filter(\.ownCopy).map(\.folder)
        default: []
        }
        var found: [(folder: URL, files: [String])] = []
        for root in roots {
            let files = await uncommittedFiles(in: root)
            if !files.isEmpty { found.append((root, files)) }
        }
        guard let first = found.first else { return nil }
        let names = first.files.prefix(3).joined(separator: ", ") + (first.files.count > 3 ? ", …" : "")
        let count = first.files.count == 1 ? "1 uncommitted change" : "\(first.files.count) uncommitted changes"
        let more = found.count > 1 ? " (and \(found.count - 1) more of the project's folders have some too)" : ""
        let short = ProjectSpaces.shortPath(first.folder)
        return ("\(short) has \(count) (\(names)) that the thread's copy doesn't have\(more): commit them first, or tell the thread about them.",
                "\(short) has uncommitted changes that the new thread's copy doesn't have.")
    }

    /// The files `git status` lists in `folder` (what isn't work, as `AgentWorktrees.workStatus`, left out). Empty when
    /// clean, or when git couldn't say.
    nonisolated static func uncommittedFiles(in folder: URL) async -> [String] {
        // (Review) As git said it: `AgentWorktrees.git` trims the output, which would cut the first line's leading space
        // (" M README.md").
        guard let status = try? await AgentWorktrees.gitRun(["status", "--porcelain", "--untracked-files=normal"], in: folder, timeout: 10,
                                                           includeErrors: false).output else { return [] }
        return paths(inStatus: AgentWorktrees.workStatus(status, in: folder))
    }

    /// The paths in `git status --porcelain` output ("src/a.swift"; a rename gives its new name).
    nonisolated static func paths(inStatus status: String) -> [String] {
        status.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            guard line.count > 3 else { return nil }
            var path = String(line.dropFirst(3))
            if let arrow = path.range(of: " -> ") { path = String(path[arrow.upperBound...]) }
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return path.isEmpty ? nil : path
        }
    }

    // MARK: Done means committed

    /// Threads whose copy holds work nobody committed (project key: the copy or workbench), as last found. Kept for this
    /// run of Aere; a copy that is gone since doesn't count.
    private static var heldWork: [UUID: URL] = [:]
    /// Threads already asked once to commit before they report done (a second done goes through).
    private static var askedToCommit: Set<UUID> = []

    /// The copy holding thread `key`'s uncommitted work (nil: none known, or the copy is gone).
    static func heldWork(of key: UUID) -> URL? {
        guard let folder = heldWork[key] else { return nil }
        guard FileManager.default.fileExists(atPath: folder.path) else {
            heldWork[key] = nil
            return nil
        }
        return folder
    }

    static func setHeldWork(_ folder: URL?, of key: UUID) {
        guard heldWork[key] != folder else { return }
        heldWork[key] = folder
        ProjectSpaces.changed()
    }

    /// The thread's copies with uncommitted changes, and those changes' files (nil: clean, or it has no copy).
    static func uncommittedWork(of chat: AgentPaneChat) async -> (folder: URL, files: [String])? {
        let place = chat.workplace
        switch place.mode {
        case .ownCopy:
            guard let copy = place.copy, FileManager.default.fileExists(atPath: copy.path) else { return nil }
            let files = await uncommittedFiles(in: copy)
            return files.isEmpty ? nil : (copy, files)
        case .workbench:
            guard let bench = place.workbench else { return nil }
            var files: [String] = []
            for part in place.parts ?? [] where part.ownCopy {
                guard let entry = part.entry, FileManager.default.fileExists(atPath: entry.path) else { continue }
                files += await uncommittedFiles(in: entry).map { "\(entry.lastPathComponent)/\($0)" }
            }
            return files.isEmpty ? nil : (bench, files)
        case .sameFolder, .none:
            return nil
        }
    }

    /// `report` with `done: true`: nil lets it through (the thread resolves when its turn ends); otherwise the answer
    /// that asks the thread to commit first (once per thread: a second done goes through, and its copy is then kept).
    static func doneRefusal(for chat: AgentPaneChat) async -> String? {
        guard let work = await uncommittedWork(of: chat) else {
            setHeldWork(nil, of: chat.projectKey)
            askedToCommit.remove(chat.projectKey)
            return nil
        }
        setHeldWork(work.folder, of: chat.projectKey)
        guard askedToCommit.insert(chat.projectKey).inserted else {
            // (Review) Asked once and done again: it goes through, and a later done (after a reopen) is asked again.
            askedToCommit.remove(chat.projectKey)
            return nil
        }
        let count = work.files.count == 1 ? "1 changed file" : "\(work.files.count) changed files"
        let names = work.files.prefix(4).joined(separator: ", ") + (work.files.count > 4 ? ", …" : "")
        return "Reported, but not marked done: your copy has \(count) nobody committed (\(names)). Commit them on your "
            + "branch and report done again, or report done again saying why they should stay uncommitted."
    }

    /// (Review) A thread said to hold uncommitted work reported again: once its copy is clean, the row stops saying so.
    static func recheckHeldWork(of chat: AgentPaneChat) async {
        guard heldWork(of: chat.projectKey) != nil, await uncommittedWork(of: chat) == nil else { return }
        setHeldWork(nil, of: chat.projectKey)
    }

    /// A thread's copy was kept when it ended because it holds work (`AgentCopyEnd`): its row and list_threads say so,
    /// and the coordinator is told once.
    static func keptWork(_ folder: URL, of chat: AgentPaneChat) {
        guard chat.projectSpaceID != nil, !chat.isCoordinator else { return }
        setHeldWork(folder, of: chat.projectKey)
        ProjectInbox.tellCoordinator(about: chat, what: "ended with changes nobody committed, kept in its copy",
                                     text: ProjectSpaces.shortPath(folder))
    }

    /// The row's words for a thread whose copy holds uncommitted work.
    static let uncommittedLine = "Uncommitted changes"
    static let keptLine = "uncommitted changes kept"

    /// (Tests) Forgets what was found.
    static func resetForTests() {
        heldWork = [:]
        askedToCommit = []
    }
}

extension AereProjects {
    /// (2026-12-18) A thread of a project with no folders works in a scratch folder of its own inside the project's
    /// (`thread-<6 hex>`), so threads don't overwrite each other's files there; the coordinator works in the project's.
    /// `create`: made now; otherwise only named (`makeThreadScratch` makes it once the thread really starts, so a box
    /// that never starts leaves no empty folder). A new chat box does start (its agent works there), so one that ends
    /// with nothing said in it keeps its folder (a retry or hand-off may still start there); only a start that fails
    /// removes a folder it made while it is still empty (`removeEmptyThreadScratch`).
    static func threadScratch(for project: AereProject, create: Bool = true) -> URL? {
        guard let scratch = scratchFolder(for: project) else { return nil }
        let name = "thread-" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(6))
        let folder = scratch.appendingPathComponent(name, isDirectory: true)
        guard create else { return folder }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        return folder
    }

    /// Makes a thread's own scratch folder named by `threadScratch(for:create: false)` (nothing for any other place).
    /// False: it couldn't be made.
    @discardableResult
    static func makeThreadScratch(_ place: AgentChatWorkplace) -> Bool {
        guard place.mode == .sameFolder, let folder = place.folder, isThreadScratch(folder) else { return true }
        return (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])) != nil
    }

    /// (Cleanup review) Removes a thread's own scratch folder (`threadScratch`) that holds nothing (a `.DS_Store`
    /// aside): for a thread that ended with nothing said in it, or never started. Nothing else is ever removed: only a
    /// real folder (not a link) named `thread-<6 hex>` directly inside a project's scratch folder. True: removed.
    @discardableResult
    static func removeEmptyThreadScratch(_ place: AgentChatWorkplace) -> Bool {
        guard place.mode == .sameFolder, let folder = place.folder?.standardizedFileURL, isThreadScratch(folder),
              isThreadScratchName(folder.lastPathComponent) else { return false }
        let manager = FileManager.default
        // `attributesOfItem` doesn't follow a link: a link named like a thread's folder is left alone.
        guard (try? manager.attributesOfItem(atPath: folder.path))?[.type] as? FileAttributeType == .typeDirectory,
              let contents = try? manager.contentsOfDirectory(atPath: folder.path),
              contents.allSatisfy({ $0 == ".DS_Store" }) else { return false }
        // (Nightly review) rmdir refuses a folder that gained a file meanwhile; removeItem would take it too.
        if contents.contains(".DS_Store") { try? manager.removeItem(at: folder.appendingPathComponent(".DS_Store")) }
        return Darwin.rmdir(folder.path) == 0
    }

    /// `thread-` and 6 lower-case hex digits, as `threadScratch` names them.
    nonisolated static func isThreadScratchName(_ name: String) -> Bool {
        guard name.hasPrefix("thread-") else { return false }
        let id = name.dropFirst("thread-".count)
        return id.count == 6 && id.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Whether `folder` is a thread's own scratch folder (`threadScratch`).
    static func isThreadScratch(_ folder: URL) -> Bool {
        let folder = folder.standardizedFileURL
        return folder.lastPathComponent.hasPrefix("thread-") && isScratchFolder(folder.deletingLastPathComponent())
    }
}
