//
//  ProjectDeletion.swift
//  Aere Browser
//
//  (Agent experience PR B) Deleting a project or a thread, with 8 s to undo (docs/design/agent-experience/design.md,
//  "Deleting a project"; mockups 10-DeleteProject and 11-AfterDelete).
//
//  - "Delete Project…" (project menu, archived projects, Command Bar) deletes at once, with Undo. Only when something can't
//    come back does the sheet ask first (`Summary.asks`, `ProjectDeleteSheetController`): an agent is working, a chat has no
//    saved session to go back to, or copies have uncommitted changes. It has exact counts of what goes and what stays, and
//    "Keep these copies" (on by default).
//  - Delete hides the project in memory only (`AereProjects.setHidden`): it leaves every list and page, its chats
//    stop, and nothing is removed from the store or the disk. A toast says "Deleted <name>" with Undo for 8 s.
//  - Undo shows it again exactly (threads that were working come back asleep). If Aere crashes meanwhile nothing was
//    deleted: the project is back at the next launch.
//  - After 8 s, when the window it was deleted in closes, or at quit, `finish` runs: `AereProjects.delete` (its chats,
//    rules, inbox), the open-in / muted keys, the artifacts hook, and the threads' own copies (`settle`), which nothing
//    touches before then: the listed ones move to `~/.aere/kept/<project>-<date>/` or are removed, as the person
//    picked; clean ones go as when any chat closes; one that changed since the sheet is kept.
//  - A thread: the same (`loss(ofThread:)`); its uncommitted files are always kept. The cards and reports about it leave the
//    coordinator's chat and come back with Undo. Its artifacts stay.
//  - "Start a New Coordinator Chat": the old one is deleted in the same way, as a thread is.
//  - The agents' own copies of all these chats go only when the delete is final, through each agent's own API
//    (`AgentChatRemoval.forget`); Undo leaves them alone.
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
        /// What was in it when it was listed: only a copy that is still just that may be removed.
        var contents = AgentCopyContents.unknown
        var line: String {
            let count = "\(label) · \(contents.hasMoreFiles ? "more than " : "")\(files) \(files == 1 ? "file" : "files")"
            // (Review) "Keep these copies" off doesn't remove it: that must not read as if it did.
            return isAlwaysKept ? "\(count) · always kept" : count
        }
        /// It holds more than files (why: `AgentCopyContents.keptBecause`).
        var isAlwaysKept: Bool { contents.isListed && contents.keptBecause != nil }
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
        /// (Managing things) The coordinator is working too; chats with no saved session; the agents that keep their copies.
        var coordinatorWorks = false
        var unsaved = 0
        var keepers: Set<AgentPaneAgentKind> = []
        /// (Project memory) Notes in its memory.
        var memoryNotes = 0
        /// (Project tools) Tools of its own.
        var tools = 0
        /// (Project skills)
        var skills = 0

        /// Something wouldn't come back with Undo, or the person has copies to decide on.
        var asks: Bool { working > 0 || coordinatorWorks || unsaved > 0 || !copies.isEmpty }

        static func == (a: Summary, b: Summary) -> Bool {
            a.memoryNotes == b.memoryNotes && a.tools == b.tools && a.skills == b.skills && a.coordinatorWorks == b.coordinatorWorks && a.unsaved == b.unsaved && a.keepers == b.keepers && a.projectID == b.projectID && a.name == b.name && a.threads == b.threads && a.allowedRules == b.allowedRules
                && a.working == b.working && a.copies == b.copies && a.artifacts?.count == b.artifacts?.count
                && a.artifacts?.bytes == b.artifacts?.bytes
        }

        /// More is lost than `shown` said: the person is asked again.
        func losesMore(than shown: Summary) -> Bool {
            working > shown.working || unsaved > shown.unsaved || (coordinatorWorks && !shown.coordinatorWorks)
        }

        /// "This deletes:" lines.
        var deletes: [String] {
            var lines = ["The coordinator chat"]
            lines.append(threads == 1 ? "1 thread and its chat" : "\(threads) threads and their chats")
            if let artifacts, artifacts.count > 0 {
                let size = ByteCountFormatter.string(fromByteCount: artifacts.bytes, countStyle: .file)
                lines.append("\(artifacts.count) \(artifacts.count == 1 ? "artifact" : "artifacts") (\(size))")
            }
            if memoryNotes > 0 { lines.append(memoryNotes == 1 ? "Its memory (1 note)" : "Its memory (\(memoryNotes) notes)") }
            if tools > 0 { lines.append(tools == 1 ? "Its 1 tool and that tool's keys" : "Its \(tools) tools and their keys") }
            if skills > 0 { lines.append(skills == 1 ? "Its 1 skill" : "Its \(skills) skills") }
            switch allowedRules {
            case 0: lines.append("Its reports")
            case 1: lines.append("Its reports and the 1 thing agents may do without asking")
            default: lines.append("Its reports and the \(allowedRules) things agents may do without asking")
            }
            return lines
        }

        var keeps: [String] {
            let names = keepers.map(AgentChatRemoval.agentName).sorted()
            let copies = names.map { "\($0)’s own copies of its chats" }
            return ["Your folders and everything in them", "Branches the threads made (aere/…) in your repos"] + copies
        }

        /// What Undo can't bring back: "2 threads are working. They'll be stopped." (nil: nothing.)
        var workingWarning: String? {
            var lines: [String] = []
            switch (working, coordinatorWorks) {
            case (0, false): break
            case (0, true): lines.append("The coordinator is working. It'll be stopped.")
            case (1, false): lines.append("1 thread is working. It'll be stopped.")
            case (_, false): lines.append("\(working) threads are working. They'll be stopped.")
            case (1, true): lines.append("The coordinator and 1 thread are working. They'll be stopped.")
            case (_, true): lines.append("The coordinator and \(working) threads are working. They'll be stopped.")
            }
            if unsaved > 0 {
                lines.append(unsaved == 1 ? "1 chat's agent has no saved session: after Undo it starts over from a summary."
                             : "\(unsaved) chats' agents have no saved session: after Undo they start over from a summary.")
            }
            return lines.isEmpty ? nil : lines.joined(separator: " ")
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
        let copies = await uncommitted(in: worktrees(of: project, threads: chatKeys(in: projectID)))
        let artifacts = await artifactSummary(of: projectID, profileID: project.profileID)
        var summary = Summary(projectID: projectID, name: project.name, threads: 0,
                              allowedRules: ProjectCoordinator.allowedKinds(in: projectID).count, working: 0, copies: copies,
                              artifacts: artifacts)
        summary.memoryNotes = ProjectMemoryTool.items(for: projectID).filter { !$0.isIndex }.count
        summary.tools = ProjectKit.tools(in: projectID).count
        summary.skills = ProjectSkills.skills(in: projectID).count
        return lookedAtAgain(summary)
    }

    /// `summary` with who works now: git and the person take their time, and an agent may have started meanwhile. (git
    /// isn't asked again here: `settle` compares every copy with what was listed, and keeps one that differs.) Nil: the project
    /// is gone.
    static func lookedAtAgain(_ summary: Summary) -> Summary? {
        let projectID = summary.projectID
        guard let project = AereProjects.project(projectID) else { return nil }
        let keys = threadKeys(in: projectID)
        let losses = (Array(keys) + [coordinatorKey(in: projectID)].compactMap { $0 }).map { (key: $0, loss: loss(ofThread: $0)) }
        var now = summary
        now.name = project.name
        now.threads = keys.count
        now.working = losses.count { keys.contains($0.key) && $0.loss == .work }
        now.coordinatorWorks = losses.contains { !keys.contains($0.key) && $0.loss == .work }
        now.unsaved = losses.count { $0.loss == .session }
        now.keepers = AgentChatRemoval.keepers(sessions(inProject: projectID).map(\.kind))
        return now
    }

    static func threadKeys(in projectID: UUID) -> Set<UUID> {
        Set(liveThreads(in: projectID).map(\.projectKey)).union(shownRecords(in: projectID).filter { $0.role == .thread }.map(\.key))
    }

    /// With its coordinator's.
    private static func chatKeys(in projectID: UUID) -> Set<UUID> {
        threadKeys(in: projectID)
            .union(ProjectSpaces.allChats.filter { $0.projectSpaceID == projectID && $0.isCoordinator }.map(\.projectKey))
            .union(ProjectChatStore.records(in: projectID).filter { $0.role == .coordinator }.map(\.key))
    }

    // MARK: What can't come back

    enum Loss: Equatable {
        /// Its agent is at work: this turn is lost.
        case work
        /// Its agent has no saved session to go back to: what was said comes back, the agent's own memory of it doesn't.
        case session

        /// The person who was told of `shown` is asked again: the one isn't said by the other.
        func isMore(than shown: Loss) -> Bool { self != shown }
    }

    /// What deleting a thread (or the coordinator's chat) loses even with Undo; nil: nothing, so nobody is asked.
    static func loss(ofThread key: UUID) -> Loss? {
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            if chat.isAtWork { return .work }
            return chat.hasBeenTalkedIn && !chat.keptAs.canBeReopened ? .session : nil
        }
        guard let record = ProjectChatStore.record(key), !record.entries.isEmpty else { return nil }
        return record.sessionID == nil ? .session : nil
    }

    /// The project's coordinator chat, once something was said in it.
    static func coordinatorKey(in projectID: UUID) -> UUID? {
        if let chat = ProjectSpaces.coordinator(in: projectID), chat.phase != .closed, chat.hasBeenTalkedIn { return chat.projectKey }
        return ProjectChatStore.coordinatorRecord(in: projectID)?.key
    }

    /// The agents' own ids of the chats with these keys (a thread, the coordinator), open or saved.
    private static func sessions(of keys: Set<UUID>) -> Set<AgentChatRemoval.Session> {
        var found = Set<AgentChatRemoval.Session>()
        for chat in ProjectSpaces.allChats where keys.contains(chat.projectKey) {
            if let id = chat.listedSessionID { found.insert(.init(kind: chat.listedKind, id: id)) }
        }
        for key in keys {
            guard let record = ProjectChatStore.record(key) else { continue }
            if let id = record.sessionID { found.insert(.init(kind: record.kind, id: id)) }
            found.formUnion((record.earlierSessions ?? []).map { .init(kind: $0.kind, id: $0.id) })
        }
        for chat in ProjectSpaces.allChats where keys.contains(chat.projectKey) {
            found.formUnion(chat.earlierSessions.map { .init(kind: $0.kind, id: $0.id) })
        }
        return found
    }

    private static func sessions(inProject id: UUID) -> Set<AgentChatRemoval.Session> {
        sessions(of: Set(ProjectSpaces.allChats.filter { $0.projectSpaceID == id }.map(\.projectKey))
            .union(ProjectChatStore.records(in: id).map(\.key)))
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

    /// The worktrees of the threads in `keys`: each chat's own copy, or every copy in its workbench, and those of folders added to it.
    /// A coordinator has only the last kind.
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
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == project.id && keys.contains(chat.projectKey) {
            let label = chat.isCoordinator ? "Coordinator" : threadLabel(number: chat.projectThreadNumber, title: ProjectSpaces.title(of: chat))
            for copy in chat.addedFolders.compactMap(\.copy) { copy.copy.map { add($0, label, [copy.folder].compactMap { $0 } + folders, copy) } }
            guard !chat.isCoordinator else { continue }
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
        for record in ProjectChatStore.records(in: project.id) where keys.contains(record.key) {
            let label = record.role == .coordinator ? "Coordinator" : threadLabel(number: record.number, title: record.title ?? "")
            for copy in (record.folders ?? []).compactMap(\.copy) {
                copy.copy.map { add($0, label, [copy.folder].compactMap { $0 } + folders, nil) }
            }
            guard record.role == .thread, let cwd = record.cwd else { continue }
            let folder = URL(fileURLWithPath: cwd, isDirectory: true)
            guard AgentWorktrees.isAereCopy(folder) else { continue }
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
            let contents = await AgentCopyContents.check(worktree.url)
            guard contents.isListed, contents.files > 0 else { continue }
            copies.append(Copy(label: worktree.label, files: contents.files, url: worktree.url, contents: contents))
        }
        return copies
    }

    /// Copies waiting to be settled after a final delete.
    struct Settlement {
        var worktrees: [Worktree]
        /// The copies the person saw listed (path: what was in it then), and whether they chose to keep them.
        var listed: [String: AgentCopyContents]
        var keep: Bool
        var name: String
        var date: Date
        var chats: [AgentPaneChat]
        weak var window: NSWindow?
    }

    private static var settlements: [UUID: Settlement] = [:]
    /// Where kept copies went (by the path they had), for "Show in Finder".
    private(set) static var keptPlaces: [String: URL] = [:]

    /// Whether a deleted project's or thread's copy at `copy` is about to be moved or removed.
    static func isSettling(_ copy: URL) -> Bool {
        settlements.values.flatMap(\.worktrees).contains { $0.url.standardizedFileURL.path == copy.standardizedFileURL.path }
    }

    /// Whether a project or thread whose Undo is still offered needs the copy at `copy`.
    static func isKeptForUndo(_ copy: URL) -> Bool { copiesKeptForUndo.contains { AgentFolderUse.covers($0, copy) } }

    /// The copies and workbenches of the projects and threads whose Undo is still offered, those of closed threads too.
    static var copiesKeptForUndo: [URL] {
        let worktrees = pending.values.flatMap(\.worktrees) + pendingThreads.values.flatMap(\.worktrees)
        let records = ProjectChatStore.records.values.filter { pending[$0.projectID] != nil || pendingThreads[$0.key] != nil }
        let folders = records.compactMap(\.cwd).map { URL(fileURLWithPath: $0, isDirectory: true) }.filter(AgentFolderUse.isAeres)
        return (worktrees.map(\.url) + folders).map(\.standardizedFileURL)
    }

    private static func settle(_ settlement: Settlement) {
        guard !settlement.worktrees.isEmpty else { return }
        let id = UUID()
        settlements[id] = settlement
        Task { @MainActor in
            for chat in settlement.chats { await chat.waitForAgentToEnd(within: AgentChatProcess.terminateGraceSeconds + 1) }
            var kept: [KeptCopy] = []
            for worktree in settlement.worktrees where settlements[id] != nil && !isUsed(worktree.url) {
                // Looked at again now: the sheet may be a while ago.
                let path = worktree.url.path
                let now = await AgentCopyContents.check(worktree.url)
                guard settlements[id] != nil, !isUsed(worktree.url), FileManager.default.fileExists(atPath: path) else { continue }
                let seen = settlement.listed[path]
                if !now.isListed {
                    kept.append(KeptCopy(url: worktree.url, because: now.keptBecause ?? "", isProblem: true))
                } else if now.files == 0 {
                    // (A copy whose chat wasn't open is left to the sweep at launch, which checks more; that leaves one with
                    // anything but files where it is, so it is said now.)
                    if let because = now.keptBecause {
                        kept.append(KeptCopy(url: worktree.url, because: because))
                    } else if let place = worktree.workplace {
                        let isGone = try? await AgentWorktrees.removeCopy(place, discardChanges: false)
                        if isGone == false { kept.append(KeptCopy(url: worktree.url, because: uncommitted)) }
                        if isGone == nil { kept.append(KeptCopy(url: worktree.url, because: "couldn't be removed", isProblem: true)) }
                    }
                } else if !settlement.keep, now.isOnlyFiles, seen == now {
                    // (R2-1) Only as the sheet showed it: one with another file, other contents or other commits since, or with
                    // commits that would go with it (the sheet counts files), is kept, whatever the box said.
                    settlements[id]?.listed[path] = nil  // (at a quit meanwhile it isn't moved half gone)
                    if await !remove(worktree) { kept.append(KeptCopy(url: worktree.url, because: "couldn't be removed", isProblem: true)) }
                } else if let place = move(worktree, name: settlement.name, date: settlement.date) {
                    // (Listed and to be kept: the toast said so.)
                    if !settlement.keep || seen == nil { kept.append(KeptCopy(url: place, because: now.keptBecause ?? (seen == nil ? uncommitted : "changed after you were asked"))) }
                } else {
                    kept.append(KeptCopy(url: worktree.url, because: "couldn't be moved", isProblem: true))
                }
                tidyHolder(of: worktree.url)
            }
            guard settlements.removeValue(forKey: id) != nil else { return }
            for bench in Set(settlement.worktrees.map { $0.url.deletingLastPathComponent() }) where AgentWorkbench.holds(bench) && !isUsed(bench)
                && !AgentWorkbench.looseFiles(in: bench, besides: settlement.worktrees.map(\.url)).isEmpty {
                kept.append(KeptCopy(url: bench, because: "has files that are nowhere else", isFolder: true))
            }
            lastKept = kept
            guard let line = keptLine(kept), let browser = settlement.window?.windowController as? BrowserWindowController else { return }
            browser.rootView.pageNotice.show(line, kind: kept.contains(where: \.isProblem) ? .problem : .saved)
        }
    }

    /// A copy that stayed although the person wasn't told it would, and why.
    struct KeptCopy: Equatable {
        var url: URL
        /// After "A thread's copy".
        var because: String
        /// Something went wrong with it.
        var isProblem = false
        /// It is a workbench.
        var isFolder = false
    }

    private static let uncommitted = "has changes that aren't committed"
    /// (Tests) What the last settled delete kept without having said so.
    private(set) static var lastKept: [KeptCopy] = []

    static func keptLine(_ kept: [KeptCopy]) -> String? {
        guard let first = kept.first(where: \.isProblem) ?? kept.first else { return nil }
        let one = "A thread's \(first.isFolder ? "folder" : "copy") \(first.because), so it's kept in \(first.url.path)."
        return kept.count == 1 ? one : "\(one) \(kept.count - 1) more \(kept.count == 2 ? "is" : "are") kept too: see Settings ▸ AI Agents ▸ More ▸ Saved copies."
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

    /// The copies a sheet or a confirm showed: path to what was in it.
    private static func shown(_ copies: [Copy]) -> [String: AgentCopyContents] {
        Dictionary(copies.map { ($0.url.path, $0.contents) }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether a chat that isn't gone for good works in the copy (it was handed over with Switch agent): one in a window, one
    /// whose Undo is still offered, or a thread that was closed.
    private static func isUsed(_ copy: URL) -> Bool {
        AgentFolderUse.need(of: copy) != nil || ProjectChatStore.records.values.contains { record in
            guard !isHidden(thread: record.key), let cwd = record.cwd else { return false }
            let folder = URL(fileURLWithPath: cwd)
            return AgentFolderUse.isAeres(folder) && AgentFolderUse.covers(folder, copy)
        }
    }

    /// Removes the copy and git's record of it (found from the project's side; without one nothing is removed).
    @discardableResult
    static func remove(_ worktree: Worktree) async -> Bool {
        // (Review) Moved out of the copies in one step first: a quit while the files go leaves no half copy that the next
        // launch would list as one with changes. What is left is finished at the next launch (`AgentWorktrees.finishRemovals`).
        guard AgentWorktrees.isInsideCopies(worktree.url), let entry = AgentWorktrees.entry(of: worktree.url, in: worktree.projects),
              let going = AgentWorktrees.setAside(worktree.url) else { return false }
        try? FileManager.default.removeItem(at: entry)
        if !testStopsBeforeDeleting { _ = await delete(going) }
        return true
    }

    /// (Tests) A quit right after the copy was set aside: its files aren't deleted yet.
    static var testStopsBeforeDeleting = false

    /// (A copy can hold a hundred thousand files: never on the main thread.)
    @concurrent
    nonisolated private static func delete(_ folder: URL) async -> Bool { (try? FileManager.default.removeItem(at: folder)) != nil }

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
        /// Its threads' copies, and which of them the sheet listed (with what was in them).
        var worktrees: [Worktree]
        var listed: [String: AgentCopyContents]
        var chats: [AgentPaneChat]
        /// The agents' own ids of its chats, and the agents the person was told keep their copies.
        var sessions: Set<AgentChatRemoval.Session>
        var keepers: Set<AgentPaneAgentKind>
        var profileID: UUID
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

    /// The toast's words: "Deleted Aere Site · 2 copies kept", and which agents keep their own copy of its chats.
    static func deletedMessage(name: String, keptCopies: Int, keepers: Set<AgentPaneAgentKind> = []) -> String {
        let first = switch keptCopies {
        case 0: "Deleted \(name)"
        case 1: "Deleted \(name) · 1 copy kept"
        default: "Deleted \(name) · \(keptCopies) copies kept"
        }
        return AgentChatRemoval.keepsCopyLine(keepers).map { "\(first). \($0)" } ?? first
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
        let worktrees = worktrees(of: project, threads: chatKeys(in: id))
        let sessions = sessions(inProject: id)
        let chats = close(ProjectSpaces.allChats.filter { $0.projectSpaceID == id })
        AereProjects.setHidden(id, true)
        NotificationCenter.default.post(name: AereArtifacts.changed, object: nil)
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(id) } }
        pending[id] = Pending(projectID: id, name: summary.name, keepCopies: keepCopies, worktrees: worktrees,
                              listed: shown(summary.copies), chats: chats, sessions: sessions, keepers: summary.keepers,
                              profileID: project.profileID, window: window, timer: work, startedAt: Date())
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        afterChange()
        return true
    }

    /// Stops `chats` (their transcripts are saved: Undo brings them back asleep). Their copies stay as they are, and so do
    /// their agents' sessions (`keepsSessions`): Undo may need them, and `finish` asks for them.
    @discardableResult
    private static func close(_ chats: [AgentPaneChat], keepsSessions: Bool = true) -> [AgentPaneChat] {
        let open = chats.filter { $0.phase != .closed }
        for chat in open {
            chat.isBeingDeleted = true
            chat.leavesSessionToDelete = keepsSessions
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
        unsentFiles.removeValue(forKey: id)?.discard()
        forgetKeys(of: id)
        AgentChatRemoval.forget(entry.sessions, profileID: entry.profileID, askAgents: true, told: entry.keepers, after: entry.chats,
                                window: entry.window?.windowController as? BrowserWindowController)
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
    static var perProjectKeys: [String] = ["aere.projects.shelfFolded", ProjectSpaces.lastThreadNumberKey, ProjectModels.key, ProjectModels.effortsKey]

    // MARK: Threads

    struct PendingThread {
        var key: UUID
        var projectID: UUID
        var projectName: String
        var worktrees: [Worktree]
        var listed: [String: AgentCopyContents]
        var chats: [AgentPaneChat]
        /// The agent's own ids of its chat.
        var sessions: Set<AgentChatRemoval.Session>
        var keepers: Set<AgentPaneAgentKind>
        var profileID: UUID
        /// "t3", as the notes for the coordinator name it. nil: it is the coordinator's own chat.
        var label: String?
        var isCoordinator: Bool
        var timer: DispatchWorkItem?
        weak var window: NSWindow?
        var startedAt: Date
    }

    private(set) static var pendingThreads: [UUID: PendingThread] = [:]

    static func isHidden(thread key: UUID) -> Bool { pendingThreads[key] != nil }

    /// (Play-test) A row of the recent chats that belongs to a project or thread being deleted.
    static func isHidden(_ saved: AgentPaneLastChat) -> Bool {
        saved.spaceID.map { pending[$0] != nil } ?? false || isHidden(session: saved.sessionID, kind: saved.kind)
    }

    /// (Managing things) A chat that is deleted, or being deleted: alone, with its project or as a thread.
    static func isHidden(session id: String, kind: AgentPaneAgentKind) -> Bool {
        if AgentChatRemoval.isGone(id, kind: kind) { return true }
        // (Review) A chat outside projects on the same session isn't deleted with the project.
        if AgentChatRemoval.belongsToPlainChat(id, kind: kind) { return false }
        let session = AgentChatRemoval.Session(kind: kind, id: id)
        return pending.values.contains { $0.sessions.contains(session) } || pendingThreads.values.contains { $0.sessions.contains(session) }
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

    /// "Delete t3? Claude Code is working on it. …": what Undo can't bring back, that its artifacts stay and, with uncommitted
    /// files in its copy, that they are kept.
    static func threadQuestion(_ label: String, agent: String, loss: Loss, files: Int) -> String {
        let question = "Delete \(label)? \(lossLine(loss, agent: agent)) Its artifacts stay."
        guard files > 0 else { return question }
        return question + " Its \(files == 1 ? "uncommitted file is" : "\(files) uncommitted files are") kept in ~/.aere/kept."
    }

    static func lossLine(_ loss: Loss, agent: String) -> String {
        switch loss {
        case .work: "\(agent) is working on it. Undo brings the chat back, but not this work."
        case .session: "\(agent) has no saved session of it. Undo brings the chat back, but \(agent) starts over from a summary."
        }
    }

    /// Hides a thread (its chat stops, its saved chat and its copy stay until `finishThread`). False: it wasn't there.
    @discardableResult
    static func beginThread(_ key: UUID, copies: [Copy] = [], in window: NSWindow?) -> Bool {
        guard pendingThreads[key] == nil, let project = project(ofThread: key) else { return false }
        let worktrees = worktrees(of: project, threads: [key])
        let open = ProjectSpaces.allChats.filter { $0.projectKey == key }
        let sessions = sessions(of: [key])
        let record = ProjectChatStore.record(key)
        let isCoordinator = open.first?.isCoordinator ?? (record?.role == .coordinator)
        let number = open.first?.projectThreadNumber ?? record?.number
        let chats = close(open)
        let work = DispatchWorkItem { MainActor.assumeIsolated { finishThread(key) } }
        pendingThreads[key] = PendingThread(key: key, projectID: project.id, projectName: project.name, worktrees: worktrees,
                                            listed: shown(copies), chats: chats, sessions: sessions,
                                            keepers: AgentChatRemoval.keepers(sessions.map(\.kind)), profileID: project.profileID,
                                            label: number.map { "t\($0)" }, isCoordinator: isCoordinator, timer: work, window: window,
                                            startedAt: Date())
        ProjectSpaces.coordinator(in: project.id)?.setCardsAside(of: key)
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        afterChange()
        return true
    }

    @discardableResult
    static func undoThread(_ key: UUID) -> Bool {
        guard let entry = pendingThreads.removeValue(forKey: key) else { return false }
        entry.timer?.cancel()
        if entry.isCoordinator {
            // The new one's empty box makes room again. (One that was written in made the delete final: `coordinatorStarted`.)
            // What was typed stays in the composer; files added to it wait for the old one.
            let box = ProjectSpaces.coordinator(in: entry.projectID)
            if let files = box?.attachments.handOverPending() {
                unsentFiles.updateValue(files, forKey: entry.projectID)?.discard()
            }
            close([box].compactMap { $0 }, keepsSessions: false)
            emptied = []
        } else {
            ProjectSpaces.coordinator(in: entry.projectID)?.endCardsAside(of: key, back: true)
            ProjectInbox.threadCameBack(in: entry.projectID)
        }
        afterChange(restored: entry.isCoordinator ? entry.projectID : nil)
        return true
    }

    /// Files added to a new coordinator chat that an Undo took away, until the old one is open again.
    private static var unsentFiles: [UUID: AgentPaneCarriedFiles] = [:]

    /// The coordinator's chat is open again: it has the files that waited for it. True: there were some.
    static func giveUnsentFiles(to chat: AgentPaneChat) -> Bool {
        guard chat.isCoordinator, let project = chat.projectSpaceID, let files = unsentFiles.removeValue(forKey: project) else { return false }
        chat.attachments.adopt(files)
        return true
    }

    /// A project's coordinator chat got its first message: the one it replaced can't come back beside it, so its delete is
    /// final and its toast goes.
    static func coordinatorStarted(_ chat: AgentPaneChat) {
        for (key, entry) in pendingThreads where entry.isCoordinator && entry.projectID == chat.projectSpaceID && key != chat.projectKey {
            (entry.window?.windowController as? BrowserWindowController)?.undoToasts.filter { $0.itemID == key }.forEach { $0.removeFromSuperview() }
            finishThread(key)
        }
    }

    /// "Start a New Coordinator Chat", while Undo still brings the old one back: a message to the new one ends that (`coordinatorStarted`),
    /// so only the person's may be the first.
    static func isReplacingCoordinator(in project: UUID) -> Bool {
        pendingThreads.values.contains { $0.isCoordinator && $0.projectID == project }
    }

    static func finishThread(_ key: UUID) {
        guard let entry = pendingThreads.removeValue(forKey: key) else { return }
        entry.timer?.cancel()
        ProjectChatStore.removeThread(key)
        // (Review M2) Nothing reopens a thread that is being deleted; if one is open all the same, it ends here.
        let late = close(ProjectSpaces.allChats.filter { $0.projectKey == key })
        let sessions = entry.sessions.union(late.compactMap { chat in chat.agentSessionID.map { .init(kind: chat.choice.kind, id: $0) } })
        // (Review) A chat outside projects on the same session keeps its row, and `forget` leaves it the session.
        AgentPaneRecentChats.forget { $0.spaceID != nil && sessions.contains(.init(kind: $0.kind, id: $0.sessionID)) }
        if !entry.isCoordinator { forgetCards(ofThread: key, label: entry.label, in: entry.projectID) }
        AgentChatRemoval.forget(sessions, profileID: entry.profileID, askAgents: true, told: entry.keepers, after: entry.chats + late,
                                window: entry.window?.windowController as? BrowserWindowController)
        settle(Settlement(worktrees: entry.worktrees, listed: entry.listed, keep: true, name: entry.projectName,
                          date: entry.startedAt, chats: entry.chats + late, window: entry.window))
        afterChange()
    }

    /// What the project still says about a deleted thread: its reports, the notes and cards kept for the coordinator, and its
    /// cards in the coordinator's chat, open or saved.
    private static func forgetCards(ofThread key: UUID, label: String?, in projectID: UUID) {
        ProjectSpaces.removeReports(ofThread: key, in: projectID)
        ProjectInbox.forget(thread: key, label: label, in: projectID)
        if let coordinator = ProjectSpaces.coordinator(in: projectID) {
            coordinator.endCardsAside(of: key, back: false)
            coordinator.forgetAwayParts(of: key)
        }
        if var record = ProjectChatStore.coordinatorRecord(in: projectID) {
            let old = record.entries
            record.entries = old.compactMap { entry in
                guard let card = entry.card else { return entry }
                var entry = entry
                entry.card = card.without(thread: key)
                return entry.card == nil ? nil : entry
            }
            if record.entries != old { ProjectChatStore.save(record) }
        }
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
        unsentFiles.values.forEach { $0.discard() }
        unsentFiles = [:]
        keptPlaces = [:]
        lastKept = []
        ItemUndo.seconds = ItemUndo.standardSeconds
        keptRootOverride = nil
        testStopsBeforeDeleting = false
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
