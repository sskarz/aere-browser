//
//  ProjectDeletion.swift
//  Aere Browser
//
//  (Agent experience PR B) Deleting a project or a thread, with 8 s to undo (docs/design/agent-experience/design.md,
//  "Deleting a project"; mockups 10-DeleteProject and 11-AfterDelete).
//
//  - "Delete Project…" (project menu, archived projects, Command Bar) opens the sheet (`ProjectDeleteSheetController`): exact
//    counts of what goes and what stays, a warning when threads are working, and the copies with uncommitted changes
//    with "Keep these copies" (on by default).
//  - Delete hides the project in memory only (`AereProjects.setHidden`): it leaves every list and page, its chats
//    stop, and nothing is removed from the store or the disk. A toast says "Deleted <name>" with Undo for 8 s.
//  - Undo shows it again exactly (threads that were working come back asleep). If Aere crashes meanwhile nothing was
//    deleted: the project is back at the next launch.
//  - After 8 s, when the window it was deleted in closes, or at quit, `finish` runs: `AereProjects.delete` (its chats,
//    rules, inbox), the open-in / muted keys, the artifacts hook, and the threads' own copies (`settle`), which nothing
//    touches before then: the listed ones move to `~/.aere/kept/<project>-<date>/` or are removed, as the person
//    picked; clean ones go as when any chat closes; one that changed since the sheet is kept.
//  - A thread: an in-place confirm ("Delete t3? Its chat goes; its artifacts stay.", and that its uncommitted files are
//    kept) and the same 8 s Undo.
//

import AereAgentKit
import AppKit

@MainActor
enum ProjectDeletion {
    // MARK: What a delete takes

    /// A thread's own copy that has changes nobody committed.
    struct Copy: Equatable {
        /// "t3 · Fix export"
        var label: String
        var files: Int
        var url: URL
        var line: String { "\(label) · \(files) \(files == 1 ? "file" : "files")" }
    }

    /// What the sheet lists.
    struct Summary: Equatable {
        var projectID: UUID
        var name: String
        var threads: Int
        var allowedRules: Int
        var working: Int
        var copies: [Copy]
        /// (PR C) Artifacts and their size.
        var artifacts: (count: Int, bytes: Int64)?

        static func == (a: Summary, b: Summary) -> Bool {
            a.projectID == b.projectID && a.name == b.name && a.threads == b.threads && a.allowedRules == b.allowedRules
                && a.working == b.working && a.copies == b.copies && a.artifacts?.count == b.artifacts?.count
                && a.artifacts?.bytes == b.artifacts?.bytes
        }

        /// "This deletes:" lines.
        var deletes: [String] {
            var lines = ["The coordinator chat"]
            lines.append(threads == 1 ? "1 thread and its chat" : "\(threads) threads and their chats")
            if let artifacts, artifacts.count > 0 {
                let size = ByteCountFormatter.string(fromByteCount: artifacts.bytes, countStyle: .file)
                lines.append("\(artifacts.count) \(artifacts.count == 1 ? "artifact" : "artifacts") (\(size))")
            }
            switch allowedRules {
            case 0: lines.append("Its reports")
            case 1: lines.append("Its reports and the 1 thing threads may do without asking")
            default: lines.append("Its reports and the \(allowedRules) things threads may do without asking")
            }
            return lines
        }

        static let keeps = ["Your folders and everything in them", "Branches the threads made (aere/…) in your repos"]

        /// "2 threads are working. They'll be stopped." (nil when none is).
        var workingWarning: String? {
            switch working {
            case 0: nil
            case 1: "1 thread is working. It'll be stopped."
            default: "\(working) threads are working. They'll be stopped."
            }
        }

        /// "2 threads' copies have changes that aren't committed:" (nil when none has).
        var copiesHeading: String? {
            switch copies.count {
            case 0: nil
            case 1: "1 thread's copy has changes that aren't committed:"
            default: "\(copies.count) threads' copies have changes that aren't committed:"
            }
        }
    }

    /// (PR C) The project's artifacts with their size, for the sheet. They are hidden with the project
    /// (`AereArtifacts.isHidden`) and go when the delete is final (`finish`).
    private static func artifactSummary(of projectID: UUID, profileID: UUID) async -> (count: Int, bytes: Int64) {
        await AereArtifacts.waitUntilLoaded()
        let artifacts = AereArtifacts.list(projectID: projectID, profileID: profileID)
        return (artifacts.count, artifacts.reduce(0) { $0 + Int64(AereArtifacts.bytes(of: $1.id)) })
    }

    /// Looks at the project's threads and their copies (git answers for each copy).
    static func summary(of projectID: UUID) async -> Summary? {
        guard let project = AereProjects.project(projectID) else { return nil }
        let live = liveThreads(in: projectID)
        let keys = Set(live.map(\.projectKey)).union(shownRecords(in: projectID).filter { $0.role == .thread }.map(\.key))
        let working = live.filter { [.running, .starting, .waiting].contains($0.phase) }.count
        let copies = await uncommitted(in: worktrees(of: project, threads: keys))
        let artifacts = await artifactSummary(of: projectID, profileID: project.profileID)
        return Summary(projectID: projectID, name: project.name, threads: keys.count,
                       allowedRules: ProjectCoordinator.allowedKinds(in: projectID).count, working: working, copies: copies,
                       artifacts: artifacts)
    }

    private static func liveThreads(in projectID: UUID) -> [AgentPaneChat] {
        ProjectSpaces.threads(in: projectID).filter { !isHidden(thread: $0.projectKey) }
    }

    /// The project's saved chats without the threads being deleted (their Undo is still offered).
    static func shownRecords(in projectID: UUID) -> [ProjectChatRecord] {
        ProjectChatStore.records(in: projectID).filter { !isHidden(thread: $0.key) }
    }

    // MARK: Threads' own copies

    /// One git worktree Aere made for a thread.
    struct Worktree {
        /// "t3 · Fix export"
        var label: String
        var url: URL
        /// The folders it may be a copy of (git's record of it is looked up there).
        var projects: [URL]
        /// How its chat worked in it, when that chat was open (a clean copy then goes, as when any chat closes).
        var workplace: AgentChatWorkplace?
    }

    /// The worktrees of the threads in `keys`: each chat's own copy, or every copy in its workbench.
    static func worktrees(of project: AereProject, threads keys: Set<UUID>) -> [Worktree] {
        let folders = project.folders.map(\.url)
        var found: [Worktree] = []
        func add(_ url: URL, _ label: String, _ projects: [URL], _ workplace: AgentChatWorkplace?) {
            let path = url.standardizedFileURL.path
            // (Review M4) Only a real worktree of one of these projects: a workbench folder itself, inside a home folder
            // that is a repository, is none.
            guard !found.contains(where: { $0.url.path == path }), AgentWorktrees.isInsideCopies(url),
                  AgentWorktrees.isWorktreeFolder(url), AgentWorktrees.entry(of: url, in: projects) != nil else { return }
            found.append(Worktree(label: label, url: url.standardizedFileURL, projects: projects, workplace: workplace))
        }
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == project.id && !chat.isCoordinator && keys.contains(chat.projectKey) {
            let label = threadLabel(number: chat.projectThreadNumber, title: ProjectSpaces.title(of: chat))
            let place = chat.workplace
            if let copy = place.copy { add(copy, label, [place.folder].compactMap { $0 } + folders, place) }
            for part in place.parts ?? [] where part.ownCopy {
                guard let entry = part.entry else { continue }
                var own = AgentChatWorkplace.ownCopy(of: part.folder)
                own.copy = entry
                own.branch = part.branch
                own.baseCommit = part.baseCommit
                add(entry, label, [part.folder] + folders, own)
            }
        }
        for record in ProjectChatStore.records(in: project.id) where record.role == .thread && keys.contains(record.key) {
            guard let cwd = record.cwd else { continue }
            let folder = URL(fileURLWithPath: cwd, isDirectory: true)
            guard AgentWorktrees.isAereCopy(folder) else { continue }
            let label = threadLabel(number: record.number, title: record.title ?? "")
            add(folder, label, folders, nil)
            // A workbench: the copies right inside it (never through its links).
            for inner in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
            where (try? inner.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true {
                add(inner, label, folders, nil)
            }
        }
        return found
    }

    /// Which of `worktrees` have changes nobody committed. One git can't answer for isn't listed (and is never removed).
    static func uncommitted(in worktrees: [Worktree]) async -> [Copy] {
        var copies: [Copy] = []
        for worktree in worktrees {
            guard let files = await AgentWorktrees.uncommittedFileCount(in: worktree.url), files > 0 else { continue }
            copies.append(Copy(label: worktree.label, files: files, url: worktree.url))
        }
        return copies
    }

    /// Copies waiting to be settled after a final delete.
    struct Settlement {
        var worktrees: [Worktree]
        /// The copies the person saw listed (path: the uncommitted files shown), and whether they chose to keep them.
        var listed: [String: Int]
        var keep: Bool
        var name: String
        var date: Date
        var chats: [AgentPaneChat]
        weak var window: NSWindow?
    }

    private static var settlements: [UUID: Settlement] = [:]
    /// Where kept copies went (by the path they had), for "Show in Finder".
    private(set) static var keptPlaces: [String: URL] = [:]

    private static func settle(_ settlement: Settlement) {
        guard !settlement.worktrees.isEmpty else { return }
        let id = UUID()
        settlements[id] = settlement
        Task { @MainActor in
            for chat in settlement.chats { await chat.waitForAgentToEnd(within: AgentChatProcess.terminateGraceSeconds + 1) }
            var failed: [URL] = []
            for worktree in settlement.worktrees where settlements[id] != nil && !isUsed(worktree.url) {
                // Looked at again now: the sheet may be a while ago.
                guard let files = await AgentWorktrees.uncommittedFileCount(in: worktree.url), settlements[id] != nil else { continue }
                if files == 0 {
                    // (A copy whose chat wasn't open is left to the sweep at launch, which checks more.)
                    if let place = worktree.workplace { _ = try? await AgentWorktrees.removeCopy(place, discardChanges: false) }
                } else if !settlement.keep, let seen = settlement.listed[worktree.url.path], seen == files {
                    // (R2-1) Only as the sheet showed it: one that changed since is kept, whatever the box said.
                    remove(worktree)
                } else if move(worktree, name: settlement.name, date: settlement.date) == nil {
                    failed.append(worktree.url)
                }
                tidyHolder(of: worktree.url)
            }
            guard settlements.removeValue(forKey: id) != nil else { return }
            if let first = failed.first, let browser = settlement.window?.windowController as? BrowserWindowController {
                let what = failed.count == 1 ? "A thread's copy couldn't be moved, so it's still in" : "\(failed.count) copies couldn't be moved. The first is still in"
                browser.rootView.pageNotice.show("\(what) \(first.path).", kind: .problem)
            }
        }
    }

    /// At quit, where git can't be waited for: the listed copies are kept (moved), even one the person chose not to keep:
    /// nothing can tell whether it changed since the sheet (R2-1). The others stay where they are; the sweep at the next
    /// launch removes clean ones and keeps the rest.
    private static func settleNow(_ settlement: Settlement) {
        for worktree in settlement.worktrees where settlement.listed[worktree.url.path] != nil && !isUsed(worktree.url) {
            _ = move(worktree, name: settlement.name, date: settlement.date)
            tidyHolder(of: worktree.url)
        }
    }

    /// The copies a sheet or a confirm showed: path to the uncommitted files it said.
    private static func shown(_ copies: [Copy]) -> [String: Int] {
        Dictionary(copies.map { ($0.url.path, $0.files) }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether a chat that isn't being deleted works in the copy (it was handed over with Switch agent).
    private static func isUsed(_ copy: URL) -> Bool {
        let path = copy.standardizedFileURL.path
        func covers(_ folder: String) -> Bool { folder == path || folder.hasPrefix(path + "/") || path.hasPrefix(folder + "/") }
        let open = ProjectSpaces.allChats.compactMap { $0.workplace.workingFolder }
        return open.contains { AgentWorktrees.isAereCopy($0) && covers($0.standardizedFileURL.path) }
            || ProjectChatStore.records.values.contains { record in
                guard !isHidden(thread: record.key), let cwd = record.cwd, AgentWorktrees.isAereCopy(URL(fileURLWithPath: cwd)) else { return false }
                return covers(URL(fileURLWithPath: cwd).standardizedFileURL.path)
            }
    }

    /// Removes the copy and git's record of it (found from the project's side; without one nothing is removed).
    @discardableResult
    static func remove(_ worktree: Worktree) -> Bool {
        guard AgentWorktrees.isInsideCopies(worktree.url), let entry = AgentWorktrees.entry(of: worktree.url, in: worktree.projects),
              (try? FileManager.default.removeItem(at: worktree.url)) != nil else { return false }
        try? FileManager.default.removeItem(at: entry)
        return true
    }

    /// Moves the copy to `kept/<project>-<date>/`, with git's record following it. Nil: it stays where it was.
    @discardableResult
    static func move(_ worktree: Worktree, name: String, date: Date) -> URL? {
        let fm = FileManager.default
        guard AgentWorktrees.isInsideCopies(worktree.url),
              let entry = AgentWorktrees.entry(of: worktree.url, in: worktree.projects) else { return nil }
        let folder = keptFolder(projectName: name, date: date)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let own = worktree.url.lastPathComponent
        var target = folder.appendingPathComponent(own, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(own)-\(n)", isDirectory: true)
            n += 1
        }
        guard (try? fm.moveItem(at: worktree.url, to: target)) != nil else { return nil }
        AgentWorktrees.connect(target, to: entry)
        keptPlaces[worktree.url.path] = target
        return target
    }

    /// The folder that held the copy goes once nothing but a workbench's links is left in it.
    private static func tidyHolder(of copy: URL) {
        let holder = copy.deletingLastPathComponent()
        guard AgentWorktrees.isInsideCopies(holder) else { return }
        let left = (try? FileManager.default.contentsOfDirectory(at: holder, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        guard left.allSatisfy({ (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true }) else { return }
        AgentWorkbench.removeLinks(in: holder)
        guard Darwin.rmdir(holder.path) == 0 else { return }
        let outer = holder.deletingLastPathComponent()
        if AgentWorktrees.isInsideCopies(outer) { _ = Darwin.rmdir(outer.path) }
    }

    /// `~/.aere/kept/Aere Site-2026-12-14`
    static func keptFolder(projectName: String, date: Date) -> URL {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        var safe = projectName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // (Review L3) A folder name holds 255 bytes: 80 letters of some scripts are more than that.
        while safe.utf8.count > 200 { safe.removeLast() }
        return keptRoot.appendingPathComponent("\(safe)-\(day.string(from: date))", isDirectory: true)
    }

    static func threadLabel(number: Int?, title: String) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number else { return name.isEmpty ? "A thread" : name }
        return name.isEmpty ? "t\(number)" : "t\(number) · \(name)"
    }

    // MARK: Pending deletes

    struct Pending {
        var projectID: UUID
        var name: String
        var keepCopies: Bool
        /// Its threads' copies, and which of them the sheet listed (with the files it showed).
        var worktrees: [Worktree]
        var listed: [String: Int]
        var chats: [AgentPaneChat]
        /// The window it was deleted in (its closing makes it final).
        weak var window: NSWindow?
        var timer: DispatchWorkItem?
        var startedAt: Date
    }

    private(set) static var pending: [UUID: Pending] = [:]
    /// How long Undo is offered: `ItemUndo.seconds`, as everywhere.
    static var undoSeconds: TimeInterval {
        get { ItemUndo.seconds }
        set { ItemUndo.seconds = newValue }
    }

    /// The toast's words: "Deleted Aere Site · 2 copies kept".
    static func deletedMessage(name: String, keptCopies: Int) -> String {
        switch keptCopies {
        case 0: "Deleted \(name)"
        case 1: "Deleted \(name) · 1 copy kept"
        default: "Deleted \(name) · \(keptCopies) copies kept"
        }
    }

    /// (Tests) Where kept copies go instead of `~/.aere/kept`.
    static var keptRootOverride: URL?

    static var keptRoot: URL {
        if let keptRootOverride { return keptRootOverride }
        return AgentWorktrees.root.deletingLastPathComponent().appendingPathComponent("kept", isDirectory: true)
    }

    /// Deletes `projectID` in memory: it leaves every list and page and its chats stop; `finish` makes it final.
    /// False: it wasn't there any more.
    @discardableResult
    static func begin(_ summary: Summary, keepCopies: Bool, in window: NSWindow?) -> Bool {
        let id = summary.projectID
        guard let project = AereProjects.project(id), pending[id] == nil else { return false }
        let keys = Set(liveThreads(in: id).map(\.projectKey)).union(shownRecords(in: id).filter { $0.role == .thread }.map(\.key))
        let worktrees = worktrees(of: project, threads: keys)
        let chats = close(ProjectSpaces.allChats.filter { $0.projectSpaceID == id })
        AereProjects.setHidden(id, true)
        NotificationCenter.default.post(name: AereArtifacts.changed, object: nil)
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(id) } }
        pending[id] = Pending(projectID: id, name: summary.name, keepCopies: keepCopies, worktrees: worktrees,
                              listed: shown(summary.copies), chats: chats, window: window, timer: work, startedAt: Date())
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        afterChange()
        return true
    }

    /// Stops `chats` (their transcripts are saved: Undo brings them back asleep). Their copies stay as they are.
    @discardableResult
    private static func close(_ chats: [AgentPaneChat]) -> [AgentPaneChat] {
        let open = chats.filter { $0.phase != .closed }
        for chat in open {
            chat.isBeingDeleted = true
            guard let controller = ProjectSpaces.controller(of: chat) else { continue }
            if controller.chat === chat { emptied.append(controller) }
            controller.closeChat(chat, ask: false, reselect: false)
        }
        return open
    }

    /// Undo: the project is back as it was (its threads asleep).
    @discardableResult
    static func undo(_ id: UUID) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        entry.timer?.cancel()
        AereProjects.setHidden(id, false)
        NotificationCenter.default.post(name: AereArtifacts.changed, object: nil)
        afterChange(restored: id)
        return true
    }

    /// Makes the delete final (8 s passed, its window closed, Aere quits).
    static func finish(_ id: UUID) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timer?.cancel()
        // Its threads deleted just before it go with it.
        for (key, thread) in pendingThreads where thread.projectID == id { finishThread(key) }
        AereArtifacts.deleteAll(inProject: id)
        AereProjects.delete(id)
        forgetKeys(of: id)
        settle(Settlement(worktrees: entry.worktrees, listed: entry.listed, keep: entry.keepCopies, name: entry.name,
                          date: entry.startedAt, chats: entry.chats, window: entry.window))
        afterChange()
    }

    /// Every pending delete started in `window` (it closes).
    static func finishAll(in window: NSWindow) {
        for (id, entry) in pending where entry.window === window { finish(id) }
        for (key, entry) in pendingThreads where entry.window === window { finishThread(key) }
    }

    /// Every pending delete, done before this returns but for the files on the stores' queues (Aere quits).
    static func finishAll() {
        for id in Array(pending.keys) { finish(id) }
        for key in Array(pendingThreads.keys) { finishThread(key) }
        let waiting = settlements.values
        settlements = [:]
        for settlement in waiting { settleNow(settlement) }
    }

    /// Settings kept per project id: where it is open, muted, and (PR C) its shelf.
    static func forgetKeys(of id: UUID) {
        let defaults = AereSettings.shared.defaults
        if var map = defaults.dictionary(forKey: AereProjects.openInKey) as? [String: String] {
            let before = map.count
            map = map.filter { $0.value != id.uuidString }
            if map.count != before { defaults.set(map, forKey: AereProjects.openInKey) }
        }
        if let muted = defaults.stringArray(forKey: ProjectSpaces.mutedKey), muted.contains(id.uuidString) {
            defaults.set(muted.filter { $0 != id.uuidString }, forKey: ProjectSpaces.mutedKey)
        }
        for key in perProjectKeys {
            guard var map = defaults.dictionary(forKey: key), map[id.uuidString] != nil else { continue }
            map[id.uuidString] = nil
            defaults.set(map, forKey: key)
        }
    }

    /// Dictionaries keyed by project id that go with it (PR C adds its shelf keys).
    static var perProjectKeys: [String] = ["aere.projects.shelfFolded", ProjectSpaces.lastThreadNumberKey]

    // MARK: Threads

    struct PendingThread {
        var key: UUID
        var projectID: UUID
        var projectName: String
        var worktrees: [Worktree]
        var listed: [String: Int]
        var chats: [AgentPaneChat]
        /// The agent's own ids of its chat (its row among the recent chats).
        var sessions: Set<String>
        var timer: DispatchWorkItem?
        weak var window: NSWindow?
        var startedAt: Date
    }

    private(set) static var pendingThreads: [UUID: PendingThread] = [:]

    static func isHidden(thread key: UUID) -> Bool { pendingThreads[key] != nil }

    /// (Play-test) A row of the recent chats that belongs to a project or thread being deleted.
    static func isHidden(_ saved: AgentPaneLastChat) -> Bool {
        saved.spaceID.map { pending[$0] != nil } ?? false || pendingThreads.values.contains { $0.sessions.contains(saved.sessionID) }
            || AgentChatRemoval.isPending(saved.sessionID)
    }

    /// The project of a thread, open or saved.
    static func project(ofThread key: UUID) -> AereProject? {
        AereProjects.project(ProjectChatStore.record(key)?.projectID
            ?? ProjectSpaces.allChats.first { $0.projectKey == key && $0.phase != .closed }?.projectSpaceID)
    }

    /// The thread's copies with uncommitted changes (for its confirm).
    static func uncommitted(ofThread key: UUID) async -> [Copy] {
        guard let project = project(ofThread: key) else { return [] }
        return await uncommitted(in: worktrees(of: project, threads: [key]))
    }

    /// "Delete t3? Its chat goes; its artifacts stay." and, with uncommitted files in its copy, that they are kept.
    static func threadQuestion(_ label: String, files: Int) -> String {
        let question = "Delete \(label)? Its chat goes; its artifacts stay."
        guard files > 0 else { return question }
        return question + " Its \(files == 1 ? "uncommitted file is" : "\(files) uncommitted files are") kept in ~/.aere/kept."
    }

    /// Hides a thread (its chat stops, its saved chat and its copy stay until `finishThread`). False: it wasn't there.
    @discardableResult
    static func beginThread(_ key: UUID, copies: [Copy] = [], in window: NSWindow?) -> Bool {
        guard pendingThreads[key] == nil, let project = project(ofThread: key) else { return false }
        let worktrees = worktrees(of: project, threads: [key])
        let open = ProjectSpaces.allChats.filter { $0.projectKey == key }
        let sessions = Set(open.compactMap(\.agentSessionID) + [ProjectChatStore.record(key)?.sessionID].compactMap { $0 })
        let chats = close(open)
        let work = DispatchWorkItem { MainActor.assumeIsolated { finishThread(key) } }
        pendingThreads[key] = PendingThread(key: key, projectID: project.id, projectName: project.name, worktrees: worktrees,
                                            listed: shown(copies), chats: chats, sessions: sessions, timer: work, window: window,
                                            startedAt: Date())
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        afterChange()
        return true
    }

    @discardableResult
    static func undoThread(_ key: UUID) -> Bool {
        guard let entry = pendingThreads.removeValue(forKey: key) else { return false }
        entry.timer?.cancel()
        afterChange()
        return true
    }

    static func finishThread(_ key: UUID) {
        guard let entry = pendingThreads.removeValue(forKey: key) else { return }
        entry.timer?.cancel()
        ProjectChatStore.removeThread(key)
        // (Review M2) Nothing reopens a thread that is being deleted; if one is open all the same, it ends here.
        let late = close(ProjectSpaces.allChats.filter { $0.projectKey == key })
        let sessions = entry.sessions.union(late.compactMap(\.agentSessionID))
        AgentPaneRecentChats.forget { sessions.contains($0.sessionID) }
        settle(Settlement(worktrees: entry.worktrees, listed: entry.listed, keep: true, name: entry.projectName,
                          date: entry.startedAt, chats: entry.chats + late, window: entry.window))
        afterChange()
    }

    // MARK: Tests

    /// Copies of final deletes still being looked at.
    static var isSettling: Bool { !settlements.isEmpty }

    static func resetForTests() {
        for entry in pending.values { entry.timer?.cancel(); AereProjects.setHidden(entry.projectID, false) }
        for entry in pendingThreads.values { entry.timer?.cancel() }
        pending = [:]
        pendingThreads = [:]
        settlements = [:]
        keptPlaces = [:]
        ItemUndo.seconds = ItemUndo.standardSeconds
        keptRootOverride = nil
    }

    /// Windows whose chat on screen was just closed by a delete.
    private static var emptied: [AgentPaneController] = []

    /// `restored`: the project an Undo brought back.
    private static func afterChange(restored: UUID? = nil) {
        ProjectSpaces.changed()
        for controller in AgentPaneController.all { controller.browser?.refreshProjectDesk() }
        // (2026-12-16, review) Only the windows it concerns: any other keeps the chat it shows.
        let concerned = emptied
        emptied = []
        for controller in concerned { controller.settleAfterDelete() }
        guard let restored else { return }
        for controller in AgentPaneController.all where controller.isOpen && controller.isDesk && controller.browser?.openProjectID == restored {
            controller.browser?.showOpenProjectOnAgentsSide()
        }
    }
}
