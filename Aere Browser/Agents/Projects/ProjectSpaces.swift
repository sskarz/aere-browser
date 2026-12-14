//
//  ProjectSpaces.swift
//  Aere Browser
//
//  (Project Spaces, step 2, 2026-12-13) A Space with a folder is a project. Agent chats started in it are its threads:
//  each works in the project's folder or (in a git project, by default) its own copy of it. The project's sidebar shows
//  the threads with their state and, under each, the tabs that agent opened; its inbox lists what needs the person.
//  (Step 3) A project can have one Lead: an ordinary agent chat that also gets Aere's project tools.
//
//  Nothing here starts anything: chats live in their window's `AgentPaneController` as before; this only reads them,
//  tells windows when something they show changed (`didChangeNotification`, at most once per run-loop turn) and keeps
//  what the project itself remembers (muted projects, reports sent by threads, the hand-off privacy line).
//
//  Rules (owner): Aere provides only UI, skill and MCP; it never changes how a harness behaves, injects no prompts and
//  hard-codes no model names. Threads only see what they're given; a thread never sees another project.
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
    /// Posted (no object) when a thread, the Lead, the inbox or a project changed.
    static let didChangeNotification = Notification.Name("aere.projectSpaces.didChange")
    static let mutedKey = "aere.projects.muted"
    static let handOffToldKey = "aere.projects.handOffTold"
    /// At most this many threads per project at once (the Lead can't start more; the person can, as before, up to the
    /// window's chat limit).
    static var maxThreadsForLead = 6
    /// Reports kept per project (newest last).
    static let maxReports = 20

    private static var scheduled = false
    private static var observers: [NSObjectProtocol] = []

    static func install() {
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(forName: Workspace.projectsDidChangeNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated {
                kinds = [:]
                changed()
            }
        })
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

    /// The project's threads (its Lead left out), oldest first. Ended ones are gone (their chat closed).
    static func threads(in spaceID: UUID) -> [AgentPaneChat] {
        // (PR 2 review) A new chat box nobody has written in yet isn't a thread (no row, no number, not in list_threads).
        allChats.filter { $0.projectSpaceID == spaceID && !$0.isLead && $0.phase != .closed && !$0.isNewChat }
    }

    /// The project's Lead, if it has one.
    static func lead(in spaceID: UUID) -> AgentPaneChat? {
        allChats.first { $0.projectSpaceID == spaceID && $0.isLead && $0.phase != .closed }
    }

    private static var threadCounters: [UUID: Int] = [:]

    /// The next thread number of a project (1, 2, 3…; never reused while Aere runs).
    static func nextThreadNumber(in spaceID: UUID) -> Int {
        let next = (threadCounters[spaceID] ?? 0) + 1
        threadCounters[spaceID] = next
        return next
    }

    /// (PR 2 review) A project's thread gets its number when its first message goes (an empty box burns none).
    static func numberIfNeeded(_ chat: AgentPaneChat) {
        guard let spaceID = chat.projectSpaceID, !chat.isLead, chat.projectThreadNumber == nil else { return }
        chat.projectThreadNumber = nextThreadNumber(in: spaceID)
    }

    /// "t3": how the Lead's tools name a thread.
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
        controller(of: chat)?.stripTitle(of: chat) ?? chat.title ?? chat.choice.displayName
    }

    // MARK: Projects

    /// "aere-browser".
    static func name(of folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }

    /// What the project's folder is (a git project, a plain folder, no git), once looked at.
    private(set) static var kinds: [String: AgentWorktrees.FolderKind] = [:]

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
        let chats = threads(in: spaceID) + (lead(in: spaceID).map { [$0] } ?? [])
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
        for report in reports[spaceID] ?? [] where !report.isRead {
            let live = allChats.first { $0.projectKey == report.chatKey && $0.phase != .closed }.map(ObjectIdentifier.init)
            items.append(InboxItem(kind: .report, chat: live, reportID: report.id, title: report.from, line: report.text, at: report.at))
        }
        let order: [InboxItem.Kind: Int] = [.needsYou: 0, .failed: 1, .review: 2, .report: 3]
        return items.sorted { a, b in
            let oa = order[a.kind] ?? 9, ob = order[b.kind] ?? 9
            return oa != ob ? oa < ob : a.at > b.at
        }
    }

    /// How many inbox items wait (the header's count).
    static func inboxCount(in spaceID: UUID) -> Int { inbox(in: spaceID).count }

    // MARK: Reports (step 3)

    struct Report: Equatable {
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

    /// A thread (or the Lead) reports back to its project: the text goes to the inbox and to the Lead.
    static func addReport(from chat: AgentPaneChat, text: String) {
        guard let space = chat.projectSpaceID else { return }
        let clean = AgentAttentionCaption.singleLine(text, limit: maxReportCharacters)
        guard !clean.isEmpty else { return }
        var list = reports[space] ?? []
        list.append(Report(chatKey: chat.projectKey, from: "\(title(of: chat)) · \(chat.choice.displayName)", text: clean, at: Date()))
        if list.count > maxReports { list.removeFirst(list.count - maxReports) }
        reports[space] = list
        changed()
    }

    /// The person opened a thread (every report it sent) or one report's inbox item: those leave the inbox.
    static func markReportsRead(in spaceID: UUID, of chat: ObjectIdentifier? = nil, report: UUID? = nil) {
        guard var list = reports[spaceID] else { return }
        let key = chat.flatMap { self.chat($0) }?.projectKey
        for index in list.indices where (key != nil && list[index].chatKey == key) || (report != nil && list[index].id == report) {
            list[index].isRead = true
        }
        reports[spaceID] = list
        changed()
    }

    static func allReports(in spaceID: UUID) -> [Report] { reports[spaceID] ?? [] }

    // MARK: The sidebar's model

    /// What one window's sidebar shows for a project Space (nil: an ordinary Space).
    static func sectionModel(for space: Space, in browser: BrowserWindowController) -> ProjectSectionModel? {
        // (Play-test) With Agents switched off the project shows nothing agent-related (its Space stays as it is).
        guard let folder = space.projectFolder, !browser.isIncognito, AereSettings.shared.agentsEnabled else { return nil }
        let exists = AgentWorkplaceMemory.isFolder(folder.path)
        var model = ProjectSectionModel(spaceID: space.id, name: name(of: folder),
                                        folderLine: shortPath(folder),
                                        folderMissing: !exists)
        model.side = ProjectSides.side(of: space.id)
        let inbox = inbox(in: space.id)
        model.inboxCount = inbox.count
        if let first = inbox.first(where: { $0.chat != nil }), let key = first.chat {
            var detail = AgentAttentionCaption.singleLine(first.line, limit: 80)
            if first.kind == .review { detail = "Ready to review" }
            model.attention = .init(chat: key, title: first.title, line: detail, isQuestion: first.kind == .needsYou)
        }
        model.isMuted = isMuted(space.id)
        model.agentKinds = availableKinds.map { kinds in AgentThreadCommand.aliases.map(\.kind).filter { kinds.contains($0) } }
        // (Review) Without creating a pane controller in every window that shows a project.
        let shownChat = browser.isAgentPaneOpen ? browser.agentPaneController.chat : nil
        let selected = browser.isShowingAgentChat ? nil : browser.selectedItemID
        func row(_ chat: AgentPaneChat) -> ProjectSectionModel.Thread {
            let status = status(of: chat)
            var line = status.line
            if status.kind == .ready || status.kind == .starting {
                if chat.hasUnseenFinish { line = "Ready to review" }
                else if let place = chat.workplace.branch.map({ "own copy · \($0)" }) ?? (chat.workplace.mode == .sameFolder ? "in the project folder" : nil) {
                    line = status.kind == .starting ? status.line : place
                }
            }
            // (Play-test) Said in every state, not only once it's done.
            if chat.startedByLead { line = "from the Lead · " + line }
            let tabs = tabsOf(chat, space: space, in: browser)
            let showsTabs = tabs.contains { $0.id == selected }
            // (Flip side) The tabs themselves sit in the desk's column: the row says how many.
            if !tabs.isEmpty, !showsTabs { line += tabs.count == 1 ? " · 1 tab" : " · \(tabs.count) tabs" }
            return ProjectSectionModel.Thread(key: ObjectIdentifier(chat), kind: chat.choice.kind, title: title(of: chat), line: line,
                                              status: status.kind, unseen: chat.hasUnseenFinish,
                                              isSelected: chat === shownChat && (browser.isShowingAgentChat || !browser.agentPaneController.isInTab),
                                              tabs: tabs, showsTabs: showsTabs)
        }
        model.lead = lead(in: space.id).map(row)
        model.threads = threads(in: space.id).map(row)
        model.workingCount = model.threads.filter { $0.status == .working }.count
        let agentTabs = threadTabIDs(for: space, in: browser)
        let own = browser.workspace.pinnedTree(in: space, visibleOnly: false).map(\.item) + browser.workspace.todayItems(in: space)
        model.tabsCount = own.filter { $0.kind == .tab && !agentTabs.contains($0.id) }.count
        return model
    }

    /// The tabs `chat`'s agent opened that this window shows in `space`.
    static func tabsOf(_ chat: AgentPaneChat, space: Space, in browser: BrowserWindowController) -> [ProjectSectionModel.Tab] {
        guard let id = chat.openSessionID, let session = AgentSessionManager.shared.sessions[id] else { return [] }
        var tabs: [ProjectSectionModel.Tab] = []
        for tabID in session.tabIDs {
            guard let item = browser.workspace.items[tabID], item.kind == .tab,
                  browser.workspace.isItem(item, visibleIn: space) else { continue }
            tabs.append(.init(id: tabID, title: item.displayTitle, isSelected: browser.selectedItemID == tabID && !browser.isShowingAgentChat))
        }
        return tabs
    }

    /// The agent tabs a project's sidebar keeps out of Today (the Agents side's threads and the Tabs side's "Agent tabs"
    /// folder show them instead).
    static func threadTabIDs(for space: Space, in browser: BrowserWindowController) -> Set<UUID> {
        guard space.projectFolder != nil, !browser.isIncognito else { return [] }
        var ids = Set<UUID>()
        for chat in threads(in: space.id) + (lead(in: space.id).map { [$0] } ?? []) {
            guard let id = chat.openSessionID, let session = AgentSessionManager.shared.sessions[id] else { continue }
            ids.formUnion(session.tabIDs)
        }
        return ids
    }

    /// (Flip side) The project's agent tabs in thread order, with how many threads opened them (the "Agent tabs" folder).
    static func agentTabs(for space: Space, in browser: BrowserWindowController) -> (ids: [UUID], threads: Int) {
        guard space.projectFolder != nil, !browser.isIncognito else { return ([], 0) }
        var ids: [UUID] = []
        var threadsWithTabs = 0
        for chat in (lead(in: space.id).map { [$0] } ?? []) + threads(in: space.id) {
            let tabs = tabsOf(chat, space: space, in: browser).map(\.id).filter { !ids.contains($0) }
            if !tabs.isEmpty { threadsWithTabs += 1 }
            ids += tabs
        }
        return (ids, threadsWithTabs)
    }

    /// The thread (or Lead) of `space` whose agent opened tab `id`.
    static func chat(owningTab id: UUID, in spaceID: UUID) -> AgentPaneChat? {
        (threads(in: spaceID) + (lead(in: spaceID).map { [$0] } ?? [])).first { chat in
            guard let session = chat.openSessionID.flatMap({ AgentSessionManager.shared.sessions[$0] }) else { return false }
            return session.tabIDs.contains(id)
        }
    }

    // MARK: Hand-off privacy line (step 3)

    /// The first hand-off in a project says once that the note goes to the other agent's provider.
    static func hasToldAboutHandOff(_ spaceID: UUID) -> Bool {
        (AereSettings.shared.defaults.stringArray(forKey: handOffToldKey) ?? []).contains(spaceID.uuidString)
    }

    static func noteToldAboutHandOff(_ spaceID: UUID) {
        var list = AereSettings.shared.defaults.stringArray(forKey: handOffToldKey) ?? []
        guard !list.contains(spaceID.uuidString) else { return }
        list.append(spaceID.uuidString)
        AereSettings.shared.defaults.set(list, forKey: handOffToldKey)
    }

    // MARK: Tests

    static func resetForTests() {
        reports = [:]
        kinds = [:]
        availableKinds = nil
        availableKindsCheckedAt = nil
        threadCounters = [:]
        maxThreadsForLead = 6
        ProjectSides.resetForTests()
        for key in [mutedKey, handOffToldKey] { AereSettings.shared.defaults.removeObject(forKey: key) }
    }
}

/// (Project Spaces) How a chat starts as part of a project.
struct AgentProjectStart {
    var spaceID: UUID
    var isLead = false
    var startedByLead = false
    /// Sent as soon as the agent is ready ("From the Lead" when `from` says so).
    var firstMessage: (text: String, from: String?)? = nil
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

    var spaceID: UUID
    var name: String
    /// "~/GitHub/aere-browser".
    var folderLine: String
    var folderMissing: Bool
    var inboxCount = 0
    var isMuted = false
    var lead: Thread?
    var threads: [Thread] = []
    var workingCount = 0
    /// (Flip side) Which face shows, how many of the person's own tabs the Tabs side holds, and what waits on them.
    var side: ProjectSide = .agents
    var tabsCount = 0
    var attention: Attention?
    /// (Front door) The agents set up on this Mac, for the first-run card (nil: not known yet).
    var agentKinds: [AgentPaneAgentKind]?
}
