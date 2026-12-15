//
//  ProjectDeletion.swift
//  Aere Browser
//
//  (Agent experience PR B) Deleting a project or a thread, with 8 s to undo (docs/design/agent-experience/design.md,
//  "Deleting a project"; mockups 10-DeleteProject and 11-AfterDelete).
//
//  - "Delete Project…" (project menu, archived projects, Command Bar) opens the sheet (`ProjectDeleteSheet`): exact
//    counts of what goes and what stays, a warning when threads are working, and the copies with uncommitted changes
//    with "Keep these copies" (on by default).
//  - Delete hides the project in memory only (`AereProjects.setHidden`): it leaves every list and page, its chats
//    stop, and nothing is removed from the store or the disk. A toast says "Deleted <name>" with Undo for 8 s.
//  - Undo shows it again exactly (threads that were working come back asleep). If Aere crashes meanwhile nothing was
//    deleted: the project is back at the next launch.
//  - After 8 s, when the window it was deleted in closes, or at quit, `finish` runs: `AereProjects.delete` (its chats,
//    rules, inbox), the open-in / muted keys, the artifacts hook, and the copies: kept ones move to
//    `~/.aere/kept/<project>-<date>/`, the others are removed.
//  - A thread: an in-place confirm ("Delete t3? Its chat goes; its artifacts stay.") and the same 8 s Undo.
//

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
        /// (PR C) Artifacts and their size; nil until artifacts exist.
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

    /// (PR C) Artifacts of a project (count, bytes) for the sheet, and their removal when the delete is final.
    static var artifactSummary: (UUID) -> (count: Int, bytes: Int64)? = { _ in nil }
    static var deleteArtifacts: (UUID) -> Void = { _ in }

    /// Looks at the project's threads and their copies (git answers for each copy).
    static func summary(of projectID: UUID) async -> Summary? {
        guard let project = AereProjects.project(projectID) else { return nil }
        let live = ProjectSpaces.allChats.filter { $0.projectSpaceID == projectID && !$0.isCoordinator && $0.phase != .closed && !$0.isNewChat }
        var keys = Set(live.map(\.projectKey))
        var candidates: [(label: String, url: URL)] = []
        for chat in live {
            if let copy = chat.workplace.copy { candidates.append((threadLabel(number: chat.projectThreadNumber, title: ProjectSpaces.title(of: chat)), copy)) }
        }
        for record in ProjectChatStore.records(in: projectID) where record.role == .thread && !keys.contains(record.key) {
            keys.insert(record.key)
            if let cwd = record.cwd, AgentWorktrees.isAereCopy(URL(fileURLWithPath: cwd)) {
                candidates.append((threadLabel(number: record.number, title: record.title ?? ""), URL(fileURLWithPath: cwd)))
            }
        }
        let working = live.filter { [.running, .starting, .waiting].contains($0.phase) }.count
        var copies: [Copy] = []
        var seen = Set<String>()
        for candidate in candidates where seen.insert(candidate.url.standardizedFileURL.path).inserted {
            guard FileManager.default.fileExists(atPath: candidate.url.path),
                  let files = await AgentWorktrees.uncommittedFileCount(in: candidate.url), files > 0 else { continue }
            copies.append(Copy(label: candidate.label, files: files, url: candidate.url))
        }
        return Summary(projectID: projectID, name: project.name, threads: keys.count,
                       allowedRules: ProjectCoordinator.allowedKinds(in: projectID).count, working: working, copies: copies,
                       artifacts: artifactSummary(projectID))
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
        var copies: [URL]
        /// The window it was deleted in (its closing makes it final).
        weak var window: NSWindow?
        var timer: DispatchWorkItem?
        var startedAt: Date
    }

    private(set) static var pending: [UUID: Pending] = [:]
    /// How long Undo is offered.
    static var undoSeconds: TimeInterval = 8
    /// (Tests) Where kept copies go instead of `~/.aere/kept`.
    static var keptRootOverride: URL?

    static var keptRoot: URL {
        if let keptRootOverride { return keptRootOverride }
        return AgentWorktrees.root.deletingLastPathComponent().appendingPathComponent("kept", isDirectory: true)
    }

    /// Deletes `projectID` in memory: it leaves every list and page and its chats stop; `finish` makes it final.
    static func begin(_ summary: Summary, keepCopies: Bool, in window: NSWindow?) {
        let id = summary.projectID
        guard AereProjects.project(id) != nil, pending[id] == nil else { return }
        // Its chats stop first (their transcripts are saved: Undo brings them back asleep).
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == id && chat.phase != .closed {
            ProjectSpaces.controller(of: chat)?.closeChat(chat, ask: false, reselect: false)
        }
        AereProjects.setHidden(id, true)
        var entry = Pending(projectID: id, name: summary.name, keepCopies: keepCopies, copies: summary.copies.map(\.url),
                            window: window, timer: nil, startedAt: Date())
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(id) } }
        entry.timer = work
        pending[id] = entry
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        afterChange()
    }

    /// Undo: the project is back as it was (its threads asleep).
    @discardableResult
    static func undo(_ id: UUID) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        entry.timer?.cancel()
        AereProjects.setHidden(id, false)
        afterChange()
        return true
    }

    /// Makes the delete final (8 s passed, its window closed, Aere quits).
    static func finish(_ id: UUID) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timer?.cancel()
        deleteArtifacts(id)
        AereProjects.delete(id)
        forgetKeys(of: id)
        settleCopies(entry.copies, keep: entry.keepCopies, projectName: entry.name, date: entry.startedAt)
        afterChange()
    }

    /// Every pending delete started in `window` (it closes).
    static func finishAll(in window: NSWindow) {
        for (id, entry) in pending where entry.window === window || entry.window == nil { finish(id) }
    }

    /// Every pending delete (Aere quits).
    static func finishAll() {
        for id in Array(pending.keys) { finish(id) }
        for id in Array(pendingThreads.keys) { finishThread(id) }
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
    static var perProjectKeys: [String] = ["aere.projects.shelfFolded"]

    /// Moves kept copies to `kept/<project>-<date>/` or removes the others. Only Aere's own copies are touched.
    @discardableResult
    static func settleCopies(_ copies: [URL], keep: Bool, projectName: String, date: Date) -> URL? {
        let fm = FileManager.default
        let existing = copies.filter { AgentWorktrees.isAereCopy($0) && fm.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return nil }
        if keep {
            let folder = keptFolder(projectName: projectName, date: date)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for copy in existing {
                var target = folder.appendingPathComponent(copy.lastPathComponent, isDirectory: true)
                var n = 2
                while fm.fileExists(atPath: target.path) {
                    target = folder.appendingPathComponent("\(copy.lastPathComponent)-\(n)", isDirectory: true)
                    n += 1
                }
                guard (try? fm.moveItem(at: copy, to: target)) != nil else { continue }
                AgentWorktrees.pointEntry(of: target)
                let holder = copy.deletingLastPathComponent()
                if AgentWorktrees.isAereCopy(holder) { _ = Darwin.rmdir(holder.path) }
            }
            return folder
        }
        for copy in existing {
            let entry = AgentWorktrees.entryFolder(of: copy)
            try? fm.removeItem(at: copy)
            if let entry { try? fm.removeItem(at: entry) }
            let holder = copy.deletingLastPathComponent()
            if AgentWorktrees.isAereCopy(holder) { _ = Darwin.rmdir(holder.path) }
        }
        return nil
    }

    /// `~/.aere/kept/Aere Site-2026-12-14`
    static func keptFolder(projectName: String, date: Date) -> URL {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let safe = projectName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return keptRoot.appendingPathComponent("\(safe)-\(day.string(from: date))", isDirectory: true)
    }

    // MARK: Threads

    struct PendingThread {
        var key: UUID
        var projectID: UUID
        var timer: DispatchWorkItem?
        weak var window: NSWindow?
    }

    private(set) static var pendingThreads: [UUID: PendingThread] = [:]

    static func isHidden(thread key: UUID) -> Bool { pendingThreads[key] != nil }

    /// Hides a thread (its chat stops, its saved chat stays until `finishThread`).
    static func beginThread(_ key: UUID, in window: NSWindow?) {
        guard pendingThreads[key] == nil else { return }
        var projectID = ProjectChatStore.record(key)?.projectID
        for chat in ProjectSpaces.allChats where chat.projectKey == key && chat.phase != .closed {
            projectID = projectID ?? chat.projectSpaceID
            ProjectSpaces.controller(of: chat)?.closeChat(chat, ask: false, reselect: false)
        }
        guard let projectID else { return }
        let work = DispatchWorkItem { MainActor.assumeIsolated { finishThread(key) } }
        pendingThreads[key] = PendingThread(key: key, projectID: projectID, timer: work, window: window)
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        afterChange()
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
        ProjectChatStore.remove(key)
        afterChange()
    }

    static func finishThreads(in window: NSWindow) {
        for (key, entry) in pendingThreads where entry.window === window || entry.window == nil { finishThread(key) }
    }

    // MARK: Tests

    static func resetForTests() {
        for entry in pending.values { entry.timer?.cancel(); AereProjects.setHidden(entry.projectID, false) }
        for entry in pendingThreads.values { entry.timer?.cancel() }
        pending = [:]
        pendingThreads = [:]
        undoSeconds = 8
        keptRootOverride = nil
    }

    private static func afterChange() {
        ProjectSpaces.changed()
        for controller in AgentPaneController.all { controller.browser?.refreshProjectDesk() }
    }
}
