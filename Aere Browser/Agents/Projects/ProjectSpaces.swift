//
//  ProjectSpaces.swift
//  Aere Browser
//
//  (Agents redesign PR 3) Projects are labels now (`AereProjects`), not Spaces: every "space id" below is a project's
//  id (a project moved over from a Space kept that Space's id). The name stays for the code that grew up with it.
//
//  (Project Spaces, step 2, 2026-12-13) A Space with a folder is a project. Agent chats started in it are its threads:
//  each works in the project's folder or (in a git project, by default) its own copy of it. The project's sidebar shows
//  the threads with their state and, under each, the tabs that agent opened; its inbox lists what needs the person.
//  (Step 3) A project can have one coordinator: an ordinary agent chat that also gets Aere's project tools.
//
//  Nothing here starts anything: chats live in their window's `AgentPaneController` as before; this only reads them,
//  tells windows when something they show changed (`didChangeNotification`, at most once per run-loop turn) and keeps
//  what the project itself remembers (muted projects, reports sent by threads, the hand-off privacy line).
//
//  Rules (owner): Aere provides only UI, skill and MCP; it never changes how a harness behaves, injects no prompts and
//  hard-codes no model names. Threads only see what they're given; a thread never sees another project. (2026-12-24)
//  A coordinator can write to another project's coordinator, no more (`ProjectMCPTools+OtherProjects.swift`).
//

import AereAgentKit
import AppKit
import Foundation
import os

/// Log lines of the agent pane and projects (`log stream --predicate 'category == "agent-projects"'`).
enum AgentPaneLog {
    nonisolated static let logger = Logger(subsystem: "com.aere.browser", category: "agent-projects")
    nonisolated static func notice(_ text: String) { logger.notice("\(text, privacy: .public)") }
}

@MainActor
enum ProjectSpaces {
    /// Posted (no object) when a thread, the coordinator, the inbox or a project changed.
    static let didChangeNotification = Notification.Name("aere.projectSpaces.didChange")
    static let mutedKey = "aere.projects.muted"
    /// Reports kept per project (newest last). There is no limit on a project's threads, and `list_threads` shows each one's latest.
    static let maxReports = 100

    private static var scheduled = false
    private static var observers: [NSObjectProtocol] = []
    /// Last derived live activity line published per project thread key so tool-to-tool changes coalesce and notify
    /// both the Mac Threads panel and remote phone project lists without spamming on unchanged token chunks.
    private static var lastPublishedActivity: [UUID: String] = [:]

    static func install() {
        guard observers.isEmpty else { return }
        // (PR 4) Saved coordinator chats and threads; the project skill as agents last got it, brought up to date.
        ProjectChatStore.load()
        ProjectInbox.install()
        // (2026-12-16) Threads whose pull request merged are resolved (looked at every few minutes; never in tests).
        if !AereBuildIdentity.isTestProcess { ProjectThreadResolving.install() }
        // (Project memory, part 3) The background tidy: checked a minute after launch and every 10 minutes (never in tests).
        if !AereBuildIdentity.isTestProcess { ProjectMemoryTidy.install() }
        // (2026-12-14) Only the Release app updates skills in the real home by itself (never a Dev, /tmp or test build).
        if ProjectSkill.homeOverride != nil || AgentConnectPolicy.current.mayRepairAtLaunch {
            Task.detached(priority: .utility) {
                ProjectSkill.migrateInstalled()
                ArtifactSkill.file.migrateInstalled()
                ChatMemorySkill.file.migrateInstalled()
                OtherMacsSkill.file.migrateInstalled()
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: AgentRunSlots.didChangeNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { changed() }
        })
        // A muted project's threads don't post system notifications (the inbox still lists them).
        AgentAttentionSignals.isMuted = { session in
            guard let chat = chat(withSession: session), let space = chat.projectSpaceID else { return false }
            return isMuted(space)
        }
    }

    /// Something a project shows changed: windows refresh once, on the next turn of the run loop.
    static func changed() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            scheduled = false
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    /// Publishes a coalesced project refresh whenever a project thread's derived live activity line changes
    /// (for example switching from one tool to another in the same turn, even while unselected or viewed only from
    /// a phone's project list).
    static func activityChanged(for chat: AgentPaneChat, force: Bool = false) {
        guard chat.projectSpaceID != nil, !chat.isCoordinator else { return }
        let line = ProjectThreadsModel.currentActivity(of: chat) ?? ""
        if force {
            lastPublishedActivity[chat.projectKey] = line
            changed()
            return
        }
        guard lastPublishedActivity[chat.projectKey] != line else { return }
        lastPublishedActivity[chat.projectKey] = line
        changed()
    }

    static func forgetActivity(of key: UUID) {
        lastPublishedActivity[key] = nil
    }

    // MARK: Chats

    /// Every chat of every window, in the order they started.
    static var allChats: [AgentPaneChat] { AgentPaneController.all.flatMap(\.chats) }

    static func controller(of chat: AgentPaneChat) -> AgentPaneController? {
        AgentPaneController.all.first { $0.chats.contains { $0 === chat } }
    }

    static func chat(withSession id: AgentSessionID) -> AgentPaneChat? {
        allChats.first { $0.openSessionID == id }
    }

    static func chat(_ key: ObjectIdentifier) -> AgentPaneChat? {
        allChats.first { ObjectIdentifier($0) == key }
    }

    /// The project's threads (its coordinator left out), oldest first. Ended ones are gone (their chat closed).
    static func threads(in spaceID: UUID) -> [AgentPaneChat] {
        // (PR 2 review) A new chat box nobody has written in yet isn't a thread (no row, no number, not in list_threads).
        allChats.filter { $0.projectSpaceID == spaceID && !$0.isCoordinator && $0.phase != .closed && !$0.isNewChat }
    }

    /// (2026-12-16) The threads that are open: not a resolved one shown to be read.
    static func activeThreads(in spaceID: UUID) -> [AgentPaneChat] {
        threads(in: spaceID).filter { !ProjectCoordinator.isResolved($0) }
    }

    /// The project's coordinator chat, if it has one (on screen as its new chat box before the first message).
    static func coordinator(in spaceID: UUID) -> AgentPaneChat? {
        allChats.first { $0.projectSpaceID == spaceID && $0.isCoordinator && $0.phase != .closed }
    }

    private static var threadCounters: [UUID: Int] = [:]
    /// (R2-2) The highest number each project gave a thread (project id: number), kept across launches: a deleted
    /// thread's number is never given again (the coordinator, reports and artifacts may still name it). It goes with
    /// the project (`ProjectDeletion.perProjectKeys`).
    static let lastThreadNumberKey = "aere.projects.lastThreadNumber"

    /// The next thread number of a project (1, 2, 3…; never reused, also after a thread is deleted and Aere relaunched).
    static func nextThreadNumber(in spaceID: UUID) -> Int {
        let defaults = AereSettings.shared.defaults
        var given = defaults.dictionary(forKey: lastThreadNumberKey) as? [String: Int] ?? [:]
        // (PR 4) Saved threads (from before a quit) keep their numbers.
        let next = max(threadCounters[spaceID] ?? 0, ProjectChatStore.maxNumber(in: spaceID), given[spaceID.uuidString] ?? 0) + 1
        threadCounters[spaceID] = next
        given[spaceID.uuidString] = next
        defaults.set(given, forKey: lastThreadNumberKey)
        return next
    }

    /// (Tests) As after a relaunch: only what is saved is known.
    static func forgetThreadCountersForTests() { threadCounters = [:] }

    /// (PR 2 review) A project's thread gets its number when its first message goes (an empty box burns none).
    static func numberIfNeeded(_ chat: AgentPaneChat) {
        guard let spaceID = chat.projectSpaceID, !chat.isCoordinator, chat.projectThreadNumber == nil else { return }
        chat.projectThreadNumber = nextThreadNumber(in: spaceID)
        // (PR 4) A chip in the coordinator chat, once the first message gave it its title.
        Task { @MainActor [weak chat] in if let chat { ProjectCoordinator.threadStarted(chat) } }
    }

    /// "t3": how the coordinator's tools name a thread.
    static func threadID(of chat: AgentPaneChat) -> String? { chat.projectThreadNumber.map { "t\($0)" } }

    /// The project's thread named `id` ("t3", "3" or "T3").
    static func thread(_ id: String, in spaceID: UUID) -> AgentPaneChat? {
        let digits = id.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "t" }
        guard let number = Int(digits) else { return nil }
        return threads(in: spaceID).first { $0.projectThreadNumber == number }
    }

    /// The agent `kind` when it is set up on this Mac (nil: not available).
    static func availableChoice(_ kind: AgentPaneAgentKind) async -> AgentPaneAgentChoice? {
        let list: [AgentPaneAgentChoice]
        if let override = AgentPaneServices.testChoicesOverride {
            list = override
        } else {
            list = await AgentPaneServices.launcher?.choices() ?? []
        }
        availableKinds = Set(list.filter(\.isAvailable).map(\.kind))
        availableKindsCheckedAt = Date()
        return list.first { $0.kind == kind && $0.isAvailable }
    }

    /// (Play-test, beta 25) The agents set up on this Mac as last seen (nil: not looked yet). Menus built at once
    /// (a right-click) list only these; they look again while the menu is open.
    static var availableKinds: Set<AgentPaneAgentKind>?
    /// (Front door) When `availableKinds` was last looked at (an empty project's card looks again after a minute, so an
    /// agent set up meanwhile shows).
    static var availableKindsCheckedAt: Date?

    static func status(of chat: AgentPaneChat) -> AgentPaneChatStatus {
        controller(of: chat)?.status(of: chat) ?? AgentPaneChatStatus.of(chat, needsYou: chat.pendingPermission != nil)
    }

    /// A chat's name: its first message, else its agent's name.
    static func title(of chat: AgentPaneChat) -> String {
        controller(of: chat)?.chatName(of: chat) ?? chat.title ?? chat.choice.displayName
    }

    // MARK: Projects

    /// "aere-browser".
    static func name(of folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }

    /// What the project's folder is (a git project, a plain folder, no git), once looked at.
    private(set) static var kinds: [String: AgentWorktrees.FolderKind] = [:]

    /// (Nightly review B8) A project's folders changed: what was seen of them is looked at again.
    static func forgetFolderKinds() { kinds = [:] }

    static func kind(of folder: URL) async -> AgentWorktrees.FolderKind {
        if let known = kinds[folder.path] { return known }
        let found = await AgentWorktrees.kind(of: folder)
        // (Nightly review) Only a git project is remembered: a plain folder can get `git init`, and the developer tools
        // can be installed, while Aere runs; the next thread then gets its own copy without a relaunch.
        if case .project = found {
            kinds[folder.path] = found
            changed()
        }
        return found
    }

    /// Where a new thread of the project in `folder` works: its own copy in a git project (unless the person asked for
    /// the folder itself), else right in the folder.
    static func workplace(for folder: URL, ownCopy: Bool = true) async -> AgentChatWorkplace {
        await workplaceSaying(for: folder, ownCopy: ownCopy).place
    }

    /// What a person reads when a thread that would get its own copy works right in the folder instead.
    static let worksInPlaceNotice = "This folder has no saved versions yet, so this thread works right in it."

    /// `workplace(for:ownCopy:)`, and `worksInPlaceNotice` when a thread meant to have its own copy works right in the
    /// folder because the git project has no commits yet (just `git init`: nothing to copy). Callers say so plainly.
    static func workplaceSaying(for folder: URL, ownCopy: Bool = true) async -> (place: AgentChatWorkplace, notice: String?) {
        guard AgentWorkplaceMemory.isFolder(folder.path) else { return (.none, nil) }
        guard ownCopy, case .project(let root) = await kind(of: folder) else { return (.sameFolder(folder), nil) }
        if await AgentWorktrees.hasNoCommitsYet(root) { return (.sameFolder(folder), worksInPlaceNotice) }
        return (.ownCopy(of: root), nil)
    }

    struct WorkplaceRefusal: Error, Equatable {
        var message: String
    }

    /// Strict workplace resolver for a project. When a folder configured as `.ownCopy` cannot be supplied as an
    /// isolated copy (missing git repo, git check failed, no commits yet, or stored `isGit == false`) and
    /// `allowFolderOverride` is false, this returns `.failure` instead of falling back to the real checkout.
    static func resolveWorkplace(for project: AereProject, ownCopy: Bool? = nil,
                                 allowFolderOverride: Bool = false) async -> Result<(place: AgentChatWorkplace, notice: String?), WorkplaceRefusal> {
        func combine(_ first: String?, _ second: String?) -> String? {
            let parts = [first, second].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        func resolveFolder(_ folder: AereProject.Folder, prefixNotice: String? = nil) async -> Result<(place: AgentChatWorkplace, notice: String?), WorkplaceRefusal> {
            let locked = folder.mode == .ownCopy && !allowFolderOverride
            let wantsCopy = locked ? true : (ownCopy ?? (folder.mode == .ownCopy))
            if locked {
                guard case .project(let root) = await kind(of: folder.url) else {
                    return .failure(.init(message: "\(folder.name) is set to its own copy, but git couldn't open it. Fix the folder or switch it to \"In this folder\" explicitly."))
                }
                if await AgentWorktrees.hasNoCommitsYet(root) {
                    return .failure(.init(message: "\(folder.name) is set to its own copy, but it has no commits yet, so Aere can't make a copy. Commit first or switch it to \"In this folder\" explicitly."))
                }
                return .success((.ownCopy(of: root), prefixNotice))
            }
            let found = await workplaceSaying(for: folder.url, ownCopy: wantsCopy)
            return .success((found.place, combine(prefixNotice, found.notice)))
        }

        switch project.folders.count {
        case 0:
            // (2026-12-18, thread safety) Each thread its own scratch folder, inside the project's (the coordinator's).
            guard let scratch = AereProjects.threadScratch(for: project, create: false) ?? AereProjects.scratchFolder(for: project) else {
                return .success((.none, nil))
            }
            return .success((.sameFolder(scratch), nil))
        case 1:
            let folder = project.folders[0]
            guard AgentWorkplaceMemory.isFolder(folder.path) else {
                return .success((.none, "\(folder.name) isn't there any more, so this thread has no folder. Change it in the project's Folders…."))
            }
            return await resolveFolder(folder)
        default:
            let present = project.folders.filter { AgentWorkplaceMemory.isFolder($0.path) }
            let missing = project.folders.count - present.count
            let notice = missing == 0 ? nil : missing == 1 ? "One of the project's folders isn't there any more, so this thread works without it."
                : "\(missing) of the project's folders aren't there any more, so this thread works without them."
            if present.count == 1 {
                return await resolveFolder(present[0], prefixNotice: notice)
            }
            if present.isEmpty { return .success((.none, notice)) }
            var parts: [AgentChatWorkplace.Part] = []
            for folder in present {
                let locked = folder.mode == .ownCopy && !allowFolderOverride
                let wantsCopy = locked ? true : (ownCopy ?? (folder.mode == .ownCopy))
                if locked {
                    guard folder.isGit, case .project(let root) = await kind(of: folder.url) else {
                        return .failure(.init(message: "\(folder.name) is set to its own copy, but git couldn't open it. Fix the folder or switch it to \"In this folder\" explicitly."))
                    }
                    if await AgentWorktrees.hasNoCommitsYet(root) {
                        return .failure(.init(message: "\(folder.name) is set to its own copy, but it has no commits yet, so Aere can't make a copy. Commit first or switch it to \"In this folder\" explicitly."))
                    }
                    parts.append(AgentChatWorkplace.Part(folder: folder.url.standardizedFileURL, ownCopy: true, requiresOwnCopy: true))
                } else {
                    parts.append(AgentChatWorkplace.Part(folder: folder.url.standardizedFileURL, ownCopy: wantsCopy && folder.isGit))
                }
            }
            return .success((.workbench(parts, project: project.name), notice))
        }
    }

    /// (Agents redesign PR 3) Where a new thread of `project` works: its scratch folder (no folders), its one folder's
    /// own copy or the folder itself (`ownCopy` nil: the folder's mode), or a workbench holding all its folders.
    /// `allowFolderOverride`: false by default so callers such as `start_thread` cannot downgrade a folder configured
    /// as `.ownCopy` to `.inPlace`; only an explicit choice by the person in the UI sets it to true.
    /// When a locked `.ownCopy` folder cannot be supplied as a copy, returns `(.none, refusal.message)`.
    static func workplaceSaying(for project: AereProject, ownCopy: Bool? = nil,
                                allowFolderOverride: Bool = false) async -> (place: AgentChatWorkplace, notice: String?) {
        switch await resolveWorkplace(for: project, ownCopy: ownCopy, allowFolderOverride: allowFolderOverride) {
        case .success(let resolved): return resolved
        case .failure(let refusal): return (.none, refusal.message)
        }
    }

    /// "~/GitHub/aere-browser" (the home folder shortened), for the project's header.
    static func shortPath(_ folder: URL) -> String {
        let home = NSHomeDirectory()
        let path = folder.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Muting

    static func isMuted(_ spaceID: UUID) -> Bool {
        (AereSettings.shared.defaults.stringArray(forKey: mutedKey) ?? []).contains(spaceID.uuidString)
    }

    static func setMuted(_ spaceID: UUID, _ muted: Bool) {
        var list = (AereSettings.shared.defaults.stringArray(forKey: mutedKey) ?? []).filter { $0 != spaceID.uuidString }
        if muted { list.append(spaceID.uuidString) }
        AereSettings.shared.defaults.set(list, forKey: mutedKey)
        changed()
    }

    // MARK: Inbox

    /// One thing in a project that waits for the person.
    struct InboxItem: Equatable {
        enum Kind: String { case needsYou = "needs you", review = "ready to review", failed, report }
        var kind: Kind
        /// The chat it is about (nil for a report whose thread has ended).
        var chat: ObjectIdentifier?
        /// A report's own id (marks just that report read).
        var reportID: UUID? = nil
        var title: String
        var line: String
        var at: Date
    }

    /// What needs the person in the project: questions first, then failures, finished work and reports, newest first.
    static func inbox(in spaceID: UUID) -> [InboxItem] {
        var items: [InboxItem] = []
        let chats = threads(in: spaceID) + (coordinator(in: spaceID).map { [$0] } ?? [])
        for chat in chats {
            let status = status(of: chat)
            let title = title(of: chat)
            let key = ObjectIdentifier(chat)
            switch status.kind {
            case .needsYou:
                items.append(InboxItem(kind: .needsYou, chat: key, title: title, line: status.line, at: Date()))
            case .failed:
                items.append(InboxItem(kind: .failed, chat: key, title: title, line: status.line, at: chat.lastTurnEndedAt ?? Date()))
            default:
                // (Play-test) A thread that reported says so in its report; it isn't listed twice.
                if chat.hasUnseenFinish, !(reports[spaceID] ?? []).contains(where: { !$0.isRead && $0.chatKey == chat.projectKey }) {
                    items.append(InboxItem(kind: .review, chat: key, title: title, line: "Ready to review",
                                           at: chat.lastTurnEndedAt ?? Date()))
                }
            }
        }
        for report in reports[spaceID] ?? [] where !report.isRead && !(report.chatKey.map(ProjectDeletion.isHidden(thread:)) ?? false) {
            let live = allChats.first { $0.projectKey == report.chatKey && $0.phase != .closed }.map(ObjectIdentifier.init)
            items.append(InboxItem(kind: .report, chat: live, reportID: report.id, title: report.from, line: report.text, at: report.at))
        }
        let order: [InboxItem.Kind: Int] = [.needsYou: 0, .failed: 1, .review: 2, .report: 3]
        return items.sorted { a, b in
            let oa = order[a.kind] ?? 9, ob = order[b.kind] ?? 9
            return oa != ob ? oa < ob : a.at > b.at
        }
    }

    /// (2026-12-16) What asks something of the person: a question waiting for them, or a thread that stopped. Only these
    /// are counted (the number on the project's row, the Tabs side's Agents count and its answer card), and each shows on
    /// the project's page: in the Threads panel's Needs you group (the header's Needs you pill), or as the coordinator's
    /// own question card. Reports and finished work ask nothing: they show in the coordinator chat and on the thread's
    /// row, and the number never counted things nothing on screen pointed to.
    static func attention(in spaceID: UUID) -> [InboxItem] {
        // (Review) A coordinator that stopped says why in its own chat, the page itself: the Threads panel and the
        // header's pill can't point to it, so it isn't counted.
        let coordinatorKey = coordinator(in: spaceID).map(ObjectIdentifier.init)
        return inbox(in: spaceID).filter { $0.kind == .needsYou || ($0.kind == .failed && $0.chat != coordinatorKey) }
    }

    /// How many things ask something of the person (the project row's count).
    static func inboxCount(in spaceID: UUID) -> Int { attention(in: spaceID).count }

    // MARK: Reports (step 3)

    /// (Review) Nonisolated: the inbox saves reports off the main actor.
    nonisolated struct Report: Equatable, Codable, Sendable {
        var id = UUID()
        /// (Review) The sending chat's `projectKey` (an ObjectIdentifier could name a later chat at the same address).
        var chatKey: UUID?
        /// "Onboarding tests · Codex".
        var from: String
        var text: String
        var at: Date
        var isRead = false
    }

    private(set) static var reports: [UUID: [Report]] = [:]
    static let maxReportCharacters = 2_000

    /// A thread (or the coordinator) reports back to its project: the text goes to the inbox and to the coordinator.
    static func addReport(from chat: AgentPaneChat, text: String, isStuck: Bool = false) {
        guard let space = chat.projectSpaceID else { return }
        let clean = AgentAttentionCaption.singleLine(text, limit: maxReportCharacters)
        guard !clean.isEmpty else { return }
        var list = reports[space] ?? []
        // (2026-12-16) Its card shows in the coordinator chat: with that chat on screen, the person has seen it.
        let seen = coordinator(in: space)?.isOnScreen() ?? false
        let report = Report(chatKey: chat.projectKey, from: "\(title(of: chat)) · \(chat.choice.displayName)", text: clean, at: Date(),
                            isRead: seen)
        list.append(report)
        reports[space] = shortened(list)
        chat.reportedThisTurn = true
        chat.reportedStuckThisTurn = isStuck
        // Interim non-stuck reports do not clear open agent handoffs (`awaitingReplyFrom`); only a reply from the
        // awaited agent (or thread resolution) clears them.
        chat.refreshRestTimer()
        ProjectCoordinator.reported(chat, text: clean, isStuck: isStuck, reportID: report.id)
        ProjectInbox.saveSoon(space)
        changed()
    }

    /// Past `maxReports` the oldest go, but never a thread's latest one.
    static func shortened(_ list: [Report]) -> [Report] {
        guard list.count > maxReports else { return list }
        var over = list.count - maxReports, seen: Set<UUID?> = []
        let isLatest = list.reversed().map { seen.insert($0.chatKey).inserted }.reversed()
        return zip(list, isLatest).filter { _, isLatest in
            guard over > 0, !isLatest else { return true }
            over -= 1
            return false
        }.map(\.0)
    }

    /// (Coordinator inbox) Reports kept on disk from before Aere restarted (newest last).
    static func restoreReports(_ list: [Report], in spaceID: UUID) {
        guard reports[spaceID] == nil, !list.isEmpty else { return }
        reports[spaceID] = shortened(list)
        changed()
    }

    /// The person opened a thread (every report it sent) or one report's inbox item: those leave the inbox. `all`: the
    /// coordinator chat, where every report's card is, was on screen.
    static func markReportsRead(in spaceID: UUID, of chat: ObjectIdentifier? = nil, report: UUID? = nil, all: Bool = false) {
        guard var list = reports[spaceID] else { return }
        let key = chat.flatMap { self.chat($0) }?.projectKey
        var marked = false
        for index in list.indices where !list[index].isRead
            && (all || (key != nil && list[index].chatKey == key) || (report != nil && list[index].id == report)) {
            list[index].isRead = true
            marked = true
        }
        guard marked else { return }
        reports[spaceID] = list
        ProjectInbox.saveSoon(spaceID)
        changed()
    }

    /// (Managing things) A thread was deleted for good: its reports go with it.
    static func removeReports(ofThread key: UUID, in spaceID: UUID) {
        guard let list = reports[spaceID], list.contains(where: { $0.chatKey == key }) else { return }
        reports[spaceID] = list.filter { $0.chatKey != key }
        ProjectInbox.saveSoon(spaceID)
    }

    static func allReports(in spaceID: UUID) -> [Report] { reports[spaceID] ?? [] }

    // MARK: The sidebar's model

    /// A saved chat's name: the one it was given or its first message (`AgentPaneRecentChats.retitle`), else its agent's name.
    static func recentTitle(_ saved: AgentPaneLastChat) -> String {
        saved.title.map { AgentAttentionCaption.singleLine($0, limit: 80) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? AereAgent(kind: saved.kind).displayName
    }

    /// The saved chats outside projects that no window has open, the one used last first, however old: not one the person
    /// closed (as a closed tab isn't listed) or deleted, nor a project's chat (those are listed in their project only).
    static func savedChats() -> [AgentPaneLastChat] {
        // (2026-12-24) Also one that is only starting on its session: it was listed twice until its agent had it.
        let open = Set(allChats.compactMap(\.listedSessionID)), closed = Set(AgentPaneClosedChats.load())
        let ofProjects = Set(ProjectChatStore.records.values.flatMap { $0.allSessions.map { AgentChatRemoval.Session(kind: $0.kind, id: $0.id) } })
        let hidden = AgentChatRemoval.gone.union(ofProjects)
        return AgentPaneRecentChats.load().filter {
            $0.spaceID == nil && !open.contains($0.sessionID) && !closed.contains($0.sessionID)
                && !hidden.contains(.init(kind: $0.kind, id: $0.sessionID))
        }
    }

    /// An open chat as the lists show it.
    static func chatRow(of chat: AgentPaneChat, isSelected: Bool = false) -> ProjectSectionModel.ChatRow {
        .init(id: .open(ObjectIdentifier(chat)), kind: chat.choice.kind, title: title(of: chat), at: chat.lastUsedAt,
              needsYou: status(of: chat).kind == .needsYou, isSelected: isSelected, isNaming: chat.isNaming)
    }

    /// What one window's sidebar shows: the Tabs | Agents switch (every Space), and on the Agents side the profile's
    /// projects (the open one with its coordinator and threads) and its other chats. Nil: a private window or Agents off.
    static func sectionModel(for space: Space, in browser: BrowserWindowController) -> ProjectSectionModel? {
        // (Play-test) With Agents switched off nothing agent-related shows.
        guard !browser.isIncognito, AereSettings.shared.agentsEnabled else { return nil }
        // (2026-12-17, no pop-in) `space`'s own open project: the slide's preview of another Space lights its row too.
        // (Your Machines) With another Mac's project on the page, nothing of this Mac's is lit.
        let showsRemote = space.id == browser.currentSpaceID && browser.isShowingRemoteProject
        let open = showsRemote ? nil : browser.openProject(in: space)
        var model = ProjectSectionModel(spaceID: open?.id, name: open?.name ?? "", folderLine: open?.folderLine ?? "",
                                        folderMissing: open.map { $0.folders.contains { ProjectFolderPresence.isMissing($0.path) } } ?? false)
        model.side = ProjectSides.side(of: space.id)
        model.agentKinds = availableKinds.map { kinds in AgentThreadCommand.aliases.map(\.kind).filter { kinds.contains($0) } }
        // (Review) Without creating a pane controller in every window that shows a project.
        // (2026-12-17) The slide's preview of another Space that opens on its Agents side: what that page shows, not
        // this Space's chat, thread or selection.
        let previewsPage = space.id != browser.currentSpaceID && browser.showsAgentsPage(space)
        let previewedChat = previewsPage && open == nil && browser.remote.space != space.id && browser.hasAgentPaneController
            ? browser.agentPaneController.deskChat(in: space) : nil
        let shownChat = previewsPage || showsRemote ? previewedChat : browser.isAgentPaneOpen ? browser.agentPaneController.chat : nil
        let panelThread = previewsPage ? nil : browser.projectPageThread
        let selected = previewsPage ? nil : browser.isShowingAgentChat ? nil : browser.selectedItemID  // a page shows no tab
        var waiting = 0
        // (Perf) Each project's inbox is gathered once here: the count and the Tabs side's answer card both read it.
        // (2026-12-16) Only what asks something of the person (`attention`).
        let projects = AereProjects.list(profileID: space.profileID)
        var inboxes: [UUID: [InboxItem]] = [:]
        for project in projects {
            let items = attention(in: project.id)
            inboxes[project.id] = items
            let count = items.count
            waiting += count
            model.projects.append(.init(id: project.id, name: project.name, icon: project.icon, needsYou: count,
                                        isOpen: project.id == open?.id))
        }
        model.archivedCount = AereProjects.list(profileID: space.profileID, archived: true).count
        model.machines = browser.remoteMachineRows(in: space)
        if !model.machines.isEmpty {
            model.thisMac = RemoteMac.name
            model.thisMacKind = RemoteMac.kind
            model.isThisMacFolded = MachineFolds.contains(MachineFolds.thisMac)
            model.showsAllChats = browser.remote.showsAllChats.contains(MachineFolds.thisMac)
        }
        waiting += model.machines.flatMap(\.projects).reduce(0) { $0 + $1.needsYou } + model.machines.flatMap(\.chats).filter(\.needsYou).count
        if let open {
            model.inboxCount = (inboxes[open.id] ?? ProjectSpaces.attention(in: open.id)).count
            model.isMuted = isMuted(open.id)
        }
        // (Flip side) The first thing waiting on the person in any project: the Tabs side's answer card.
        for project in projects {
            if let first = (inboxes[project.id] ?? []).first(where: { $0.chat != nil }), let key = first.chat {
                let detail = AgentAttentionCaption.singleLine(first.line, limit: 80)
                model.attention = .init(chat: key, title: first.title, line: detail, isQuestion: first.kind == .needsYou)
                break
            }
        }
        model.waitingCount = waiting
        func row(_ chat: AgentPaneChat) -> ProjectSectionModel.Thread {
            let status = status(of: chat)
            var line = status.line
            if status.kind == .ready || status.kind == .starting {
                if chat.hasUnseenFinish { line = "Ready to review" }
                else if let place = chat.workplace.branch.map({ "own copy · \($0)" })
                            ?? (chat.workplace.mode == .workbench ? chat.workplace.folderName
                                : chat.workplace.mode == .sameFolder ? "in the project folder" : nil) {
                    line = status.kind == .starting ? status.line : place
                }
            }
            // (Play-test) Said in every state, not only once it's done.
            if chat.startedByCoordinator { line = "from the coordinator · " + line }
            let tabs = tabsOf(chat, space: space, in: browser)
            let showsTabs = tabs.contains { $0.id == selected }
            // (Flip side) The tabs themselves sit in the desk's column: the row says how many.
            if !tabs.isEmpty, !showsTabs { line += tabs.count == 1 ? " · 1 tab" : " · \(tabs.count) tabs" }
            return ProjectSectionModel.Thread(key: ObjectIdentifier(chat), kind: chat.choice.kind, title: title(of: chat), line: line,
                                              status: status.kind, unseen: chat.hasUnseenFinish,
                                              isSelected: (chat === shownChat || chat === panelThread) && (browser.isShowingAgentChat || !browser.agentPaneController.isInTab),
                                              tabs: tabs, showsTabs: showsTabs)
        }
        if let open {
            model.threads = threads(in: open.id).map(row)
        }
        // The profile's chats that belong to no project, all of them, the one used last first.
        var chats: [ProjectSectionModel.ChatRow] = []
        for chat in allChats where chat.projectSpaceID == nil && !chat.isNewChat && chat.phase != .closed {
            let profile = chat.profileID ?? controller(of: chat)?.browser?.currentSpace.profileID
            guard profile == space.profileID else { continue }
            chats.append(chatRow(of: chat, isSelected: chat === shownChat))
        }
        let onItsWay = previewsPage || showsRemote || !browser.isAgentPaneOpen ? nil : browser.agentPaneController.chatOnItsWay?.sessionID
        // (PR 3 review) Only this profile's (records from before profiles were saved aren't listed).
        // (Perf) The Tabs side doesn't show them.
        for saved in model.side == .agents ? savedChats() : [] where saved.profileID == space.profileID {
            chats.append(.init(id: .recent(saved), kind: saved.kind, title: recentTitle(saved), at: saved.savedAt ?? .distantPast,
                               needsYou: false, isSelected: onItsWay == saved.sessionID))
        }
        model.chats = chats.sorted { $0.at > $1.at }
        model.agents = agentsNow(of: space, projects: Set(projects.map(\.id)), needYou: waiting)
        return model
    }

    /// What the agents of `space`'s profile are doing, in its projects and in its other chats: Cue on the sidebar's Agents
    /// button shows it (docs/features/cue-mascot.md).
    private static func agentsNow(of space: Space, projects: Set<UUID>, needYou: Int) -> ProjectSectionModel.Agents {
        var agents = ProjectSectionModel.Agents(needYou: needYou)
        for chat in allChats where !chat.isNewChat && chat.phase != .closed {
            let isHere = chat.projectSpaceID.map(projects.contains)
                ?? ((chat.profileID ?? controller(of: chat)?.browser?.currentSpace.profileID) == space.profileID)
            guard isHere else { continue }
            let status = status(of: chat).kind
            // (A project's questions are counted already.)
            if status == .needsYou, chat.projectSpaceID == nil { agents.needYou += 1 }
            if status == .working {
                agents.isWorking = true
            } else if chat.lastTurnWentWell, let end = chat.lastTurnEndedAt { agents.lastFinish = max(end, agents.lastFinish ?? end) }
        }
        return agents
    }

    /// The tabs `chat`'s agent opened that this window shows in `space`. (Lend a tab) Not a tab the person lent it: that
    /// one stays where the person keeps it.
    static func tabsOf(_ chat: AgentPaneChat, space: Space, in browser: BrowserWindowController) -> [ProjectSectionModel.Tab] {
        guard let id = chat.openSessionID, let session = AgentSessionManager.shared.sessions[id] else { return [] }
        var tabs: [ProjectSectionModel.Tab] = []
        for tabID in session.ownTabIDs {
            guard let item = browser.workspace.items[tabID], item.kind == .tab,
                  browser.workspace.isItem(item, visibleIn: space) else { continue }
            tabs.append(.init(id: tabID, title: item.displayTitle, isSelected: browser.selectedItemID == tabID && !browser.isShowingAgentChat))
        }
        return tabs
    }

    /// (Flip side) The project's agent tabs in thread order, with how many threads opened them: the rows of the "Agent tabs"
    /// folder, which Today leaves out. (2026-12-22) Also tabs on the person's own data ("Let agents use my signed-in
    /// sessions"). Not one the person pinned, made a favorite or put in a folder of theirs: it has its place there.
    static func agentTabs(for space: Space, in browser: BrowserWindowController) -> (ids: [UUID], threads: Int) {
        guard !browser.isIncognito, AereSettings.shared.agentsEnabled else { return ([], 0) }
        var ids: [UUID] = []
        var threadsWithTabs = 0
        for chat in projectChats {
            let tabs = tabsOf(chat, space: space, in: browser).map(\.id)
                .filter { id in
                    guard let item = browser.workspace.items[id], item.section == .today, item.parentID == nil else { return false }
                    return !ids.contains(id)
                }
            if !tabs.isEmpty { threadsWithTabs += 1 }
            ids += tabs
        }
        return (ids, threadsWithTabs)
    }

    /// (PR 3) Every project's Coordinators and threads (their tabs fold into the Tabs side's "Agent tabs" in any Space).
    static var projectChats: [AgentPaneChat] {
        allChats.filter { $0.projectSpaceID != nil && $0.phase != .closed && !$0.isNewChat }.sorted { a, b in a.isCoordinator && !b.isCoordinator }
    }

    /// The thread (or coordinator) of any project whose agent opened tab `id` (tabs of every project's threads count,
    /// whichever Space shows them).
    static func chat(owningTab id: UUID) -> AgentPaneChat? {
        projectChats.first { chat in
            guard let session = chat.openSessionID.flatMap({ AgentSessionManager.shared.sessions[$0] }) else { return false }
            return session.ownTabIDs.contains(id)
        }
    }

    // MARK: Tests

    static func resetForTests() {
        ProjectForwards.resetForTests()
        ProjectThreadEdits.resetForTests()
        ProjectThreadMerge.resetForTests()
        reports = [:]
        lastPublishedActivity = [:]
        kinds = [:]
        availableKinds = nil
        availableKindsCheckedAt = nil
        threadCounters = [:]
        ProjectSides.resetForTests()
        ProjectCoordinator.resetForTests()
        ProjectInbox.resetForTests()
        ProjectThreadResolving.resetForTests()
        ProjectMemoryTidy.resetForTests()
        ProjectThreadSafety.resetForTests()
        ProjectKit.resetForTests()
        AereSettings.shared.defaults.removeObject(forKey: mutedKey)
    }
}

/// (Project Spaces) How a chat starts as part of a project.
/// (PR agent commands, review) Who started a project thread: the coordinator is told so, and `list_threads` says it.
/// Kept with the thread's record and carried through an agent switch and Try again.
nonisolated enum ProjectThreadOrigin: String, Codable, Sendable {
    /// The person, from the panel, the sidebar or `@agent` in the Command Bar.
    case person
    /// The coordinator's `start_thread`.
    case coordinator
    /// The person pressed Start on the coordinator's plan card.
    case plan
    /// The person handed another thread over to a new agent (Hand to).
    case handOff

    /// The end of a note line about the thread ("" for the coordinator's own).
    var noteSuffix: String {
        switch self {
        case .person: " (The person started this thread, not you.)"
        case .plan: " (The person started this thread from your plan.)"
        case .handOff: " (The person handed this thread over from another one, not you.)"
        case .coordinator: ""
        }
    }

    /// How `list_threads` says who started it.
    var listLabel: String {
        switch self {
        case .person: "started by the person"
        case .plan: "started by the person from your plan"
        case .handOff: "handed over by the person"
        case .coordinator: "started by the coordinator"
        }
    }
}

/// Explicit per-thread overrides requested via `start_thread(model?, effort?)`, validated fail-closed before startup
/// and confirmed against the new session before its first task runs.
struct ExplicitStartupOverrides: Equatable, Codable, Sendable {
    var model: String?
    /// Effort value paired with the exact target model ID it was validated against.
    var effort: String?
    var effortTargetModel: String?
    /// Options cache generation captured during validation (in-memory only).
    var expectedGeneration: Int?

    private enum CodingKeys: String, CodingKey {
        case model, effort, effortTargetModel
    }
}

struct AgentProjectStart {
    var spaceID: UUID
    var isCoordinator = false
    var startedByCoordinator = false
    /// (Review) Who started the thread; nil: the coordinator when `startedByCoordinator`, else the person.
    var origin: ProjectThreadOrigin? = nil
    /// Sent as soon as the agent is ready ("From the coordinator" when `from` says so).
    var firstMessage: (text: String, from: String?)? = nil
    /// (2026-12-17) The first message is the person's own, forwarded by the coordinator: its note and files.
    var firstForward: AgentPaneForward? = nil
    /// The key it already has on the phone that starts it.
    var key: UUID? = nil
    /// Explicit MCP startup overrides (`start_thread(model?, effort?)`). Held until confirmed by the new session.
    var startupOverrides: ExplicitStartupOverrides? = nil
}

/// What a project Space's sidebar section draws.
struct ProjectSectionModel: Equatable {
    struct Tab: Equatable {
        var id: UUID
        var title: String
        var isSelected: Bool
    }

    struct Thread: Equatable {
        var key: ObjectIdentifier
        var kind: AgentPaneAgentKind
        var title: String
        /// "Working", "Needs you · Run npm test?", "own copy · aere/claude-3f2a", "Ready to review" (· "2 tabs").
        var line: String
        var status: AgentPaneChatStatus.Kind
        var unseen: Bool
        var isSelected: Bool
        var tabs: [Tab]
        /// (Flip side) Its tabs are listed under it (only while one of them is in front).
        var showsTabs = false
    }

    /// (Flip side) The first thing waiting on the person: the Tabs side's answer card.
    struct Attention: Equatable {
        var chat: ObjectIdentifier
        var title: String
        var line: String
        /// A question (permission) rather than finished work or a stop.
        var isQuestion: Bool
    }

    /// What the profile's agents are doing.
    struct Agents: Equatable {
        var isWorking = false
        var needYou = 0
        /// When one last finished what it was asked.
        var lastFinish: Date?
    }

    /// (PR 3) A project's row on the Agents side.
    struct ProjectRow: Equatable {
        var id: UUID
        var name: String
        var icon: ProjectIcon
        var needsYou: Int
        var isOpen: Bool
    }

    /// (Your Machines) Another Mac, and its projects under it. `status`: nothing while it is connected.
    struct MachineGroup: Equatable {
        var id: UUID
        var name: String
        var isOn: Bool
        var status: String
        var kind: RemoteMachineKind = .mac
        var projects: [ProjectRow]
        /// Its chats outside projects.
        var chats: [MachineChat] = []
        /// Something new can be asked for there: it has a +.
        var hasPlus = false
        /// (Screen and terminal) It has terminals to offer.
        var hasTerminal = false
        /// Its screen can be shown.
        var hasScreen = false
        /// The page of the machine itself is open.
        var isOpen = false
        /// Only its name shows.
        var isFolded = false
        /// All its chats are listed, not only the first few.
        var showsAll = false

        var isEmpty: Bool { projects.isEmpty && chats.isEmpty }
        var shownProjects: [ProjectRow] { isFolded ? [] : projects }
        var shownChats: ArraySlice<MachineChat> { isFolded ? [] : showsAll ? chats[...] : chats.prefix(ProjectSectionModel.fewChats) }
        var hasMore: Bool { !isFolded && chats.count > ProjectSectionModel.fewChats }
        /// How much waits for the person in what doesn't show: under its name, or behind "Show more".
        var hiddenNeeds: Int { (isFolded ? projects.reduce(0) { $0 + $1.needsYou } : 0) + chats.dropFirst(shownChats.count).filter(\.needsYou).count }
    }

    /// (Your Machines) The chats listed under a machine before "Show more".
    static let fewChats = 4

    struct MachineChat: Equatable {
        var id: UUID
        var title: String
        /// The agent's raw kind.
        var agent: String
        var at: Date?
        var needsYou: Bool
        var isOpen: Bool
    }

    /// (PR 3) A chat that belongs to no project: one open in a window, or a recent one that can be reopened.
    struct ChatRow: Equatable {
        enum ID: Equatable {
            case open(ObjectIdentifier)
            case recent(AgentPaneLastChat)
        }

        var id: ID
        var kind: AgentPaneAgentKind
        var title: String
        var at: Date
        var needsYou: Bool
        var isSelected: Bool
        /// (2026-12-25) Its name is on its way: a small pen stands for it.
        var isNaming = false

        /// (Managing things) The same for the same chat while it is open and once it is a saved one.
        @MainActor var key: String {
            switch id {
            case .recent(let saved): return "\(saved.kind.rawValue)|\(saved.sessionID)"
            case .open(let key):
                let chat = ProjectSpaces.chat(key)
                return (chat?.listedSessionID).map { "\((chat?.listedKind ?? kind).rawValue)|\($0)" } ?? "open|\(key.hashValue)"
            }
        }
    }

    /// (PR 3) A thread of the open project that finished ("Show threads that finished").
    struct Finished: Equatable {
        var saved: AgentPaneLastChat
        var title: String
    }

    /// The open project (nil: none is open; the Agents side lists projects and chats only).
    var spaceID: UUID?
    var name: String
    /// "~/GitHub/aere-browser".
    var folderLine: String
    var folderMissing: Bool
    var inboxCount = 0
    var isMuted = false
    var threads: [Thread] = []
    /// (Flip side) Which face shows, and what waits on the person.
    var side: ProjectSide = .agents
    var attention: Attention?
    /// (Front door) The agents set up on this Mac, for the first-run card (nil: not known yet).
    var agentKinds: [AgentPaneAgentKind]?
    /// (PR 3) The Agents side's lists.
    var projects: [ProjectRow] = []
    var archivedCount = 0
    /// (Your Machines) The person's other Macs and their projects.
    var machines: [MachineGroup] = []
    /// This Mac's name, for its own projects' heading beside those.
    var thisMac = ""
    var thisMacKind: RemoteMachineKind = .mac
    /// With other machines in the list this Mac's projects and chats stand under its name, as theirs do.
    var isByMachine: Bool { !machines.isEmpty }
    var isThisMacFolded = false
    var showsAllChats = false
    private var isFolded: Bool { isByMachine && isThisMacFolded }
    var shownProjects: [ProjectRow] { isFolded ? [] : projects }
    var showsArchived: Bool { !isFolded && archivedCount > 0 }
    /// How many of `chats` are listed, from the first.
    var shownChatCount: Int { !isByMachine || (showsAllChats && !isFolded) ? chats.count : isFolded ? 0 : min(Self.fewChats, chats.count) }
    var hasMoreChats: Bool { isByMachine && !isFolded && chats.count > Self.fewChats }
    /// As a machine's (`MachineGroup.hiddenNeeds`).
    var hiddenNeeds: Int { (isFolded ? projects.reduce(0) { $0 + $1.needsYou } : 0) + chats.dropFirst(shownChatCount).filter(\.needsYou).count }
    var chats: [ChatRow] = []
    var finished: [Finished] = []
    /// Waiting on the person across the profile's projects (the switch's red count on the Tabs side; its only number).
    var waitingCount = 0
    var agents = Agents()
}
