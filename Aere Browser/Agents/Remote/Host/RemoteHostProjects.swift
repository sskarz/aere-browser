//
//  RemoteHostProjects.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) What the person makes on this Mac from another one: a project in any folder, a chat outside
//  projects, a new folder. The same as pressing it here, with nothing coming forward on this Mac's screen.
//

import AereAgentKit
import AppKit

@MainActor
enum RemoteHostProjects {
    // MARK: Agents

    /// The agents that are ready here, as last looked. Nil: not looked yet.
    private(set) static var agents: [RemoteAgent]?
    /// The same, as a chat here starts with them.
    private(set) static var ready: [AgentPaneAgentChoice] = []
    private static var looking: Task<Void, Never>?

    /// Looks which agents are ready, and says so to every device when that changed. While a look runs, waits for that one.
    static func lookForAgents() async {
        if let looking { return await looking.value }
        let look = Task {
            defer { looking = nil }
            await self.look()
        }
        looking = look
        await look.value
    }

    private static func look() async {
        let list = if let override = AgentPaneServices.testChoicesOverride { override } else { await AgentPaneServices.launcher?.choices() ?? [] }
        ready = AgentPaneAgentPicking.ready(list, signedOut: AgentPaneSignInMemory.load())
        let now = ready.map { RemoteAgent(kind: $0.kind.rawValue, name: $0.displayName, isSignedOut: AgentPaneSignInMemory.signedOutInSettings.contains($0.kind) ? true : nil) }
        guard now != agents else { return }
        agents = now
        RemoteHost.shared.projectsChanged()
    }

    // MARK: Folders

    static var home: String { AereLaunchOptions.current.isUITesting || AereBuildIdentity.isTestProcess ? homeOverride ?? NSHomeDirectory() : NSHomeDirectory() }
    /// (Tests)
    static var homeOverride: String?

    /// macOS may ask on this Mac's screen whether Aere may look into Documents, Desktop or Downloads, and makes it wait until somebody
    /// answers: then the other Mac is told, not left waiting.
    static func folders(_ path: String?) async -> RemoteFolders {
        let home = home, recent = recentFolders(), whole = path.map { RemoteFolderLook.whole($0, home: home) } ?? home
        let silent = RemoteFolders(path: whole, parent: whole == "/" ? nil : (whole as NSString).deletingLastPathComponent, folders: [],
                                   problem: "\(RemoteFolderLook.short(whole, home: home)) doesn\u{2019}t answer. macOS may be asking on \(RemoteMac.name)\u{2019}s screen whether Aere may look into it. Answer there once.")
        // Each that waits for macOS holds a thread.
        guard looks < 8 else { return silent }
        looks += 1
        return await withCheckedContinuation { continuation in
            var waits: CheckedContinuation<RemoteFolders, Never>? = continuation
            func answer(_ folders: RemoteFolders) {
                waits?.resume(returning: folders)
                waits = nil
            }
            Task { @MainActor in
                let found = await Self.offMain { RemoteFolderLook.list(path, home: home, recent: recent) }
                looks -= 1
                answer(found)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { answer(silent) } }
        }
    }
    private static var looks = 0

    /// On a thread of its own: one that waits for macOS' question must not hold up others.
    nonisolated private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: work()) }
        }
    }

    private static func recentFolders() -> [String] {
        AgentWorkplaceMemory.recentFolders.map(\.path) + AereProjects.allOpen().flatMap { $0.folders.map(\.path) }
    }

    // MARK: Projects

    static func change(_ change: RemoteProjectChange) async -> String? {
        switch change {
        case .add(let folder, let name, let agent, let icon): return await add(folder, name: name, agent: agent, icon: icon)
        case .rename(let id, let name):
            guard AereProjects.project(id) != nil else { return "This project isn\u{2019}t there any more." }
            AereProjects.edit(id) { $0.name = String(name.prefix(200)) }
            return nil
        case .remove(let id):
            guard let summary = await ProjectDeletion.summary(of: id) else { return nil }
            // Its person answered on the other Mac already; copies with work that isn't committed stay.
            _ = ProjectDeletion.begin(summary, keepCopies: true, in: nil)
            return nil
        case .makeFolder(let path):
            let home = home
            return await offMain { RemoteFolderLook.make(path, home: home) }
        case .lookForAgents:
            await lookForAgents()
            Task { await RemoteHostOptions.askAgents() }
            return nil
        }
    }

    /// Where a project here is made: the profile of the window the person used last.
    static var profile: UUID? {
        let app = AereAppController.shared
        let browser = app.currentBrowser.flatMap { $0.isIncognito ? nil : $0 } ?? app.browserControllers.first { !$0.isIncognito }
        return browser?.currentSpace.profileID ?? app.workspace?.profiles.first?.id
    }

    private static func add(_ folder: String, name: String?, agent: String?, icon: String?) async -> String? {
        var folders: [AereProject.Folder] = []
        let typed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let profile else { return "Aere has no window open on that Mac." }
        if !typed.isEmpty {
            let path = RemoteFolderLook.whole(typed, home: home), url = URL(fileURLWithPath: path, isDirectory: true)
            guard path != "/" else { return "A whole disk can\u{2019}t be a project." }
            guard await offMain({ AgentWorkplaceMemory.isFolder(path) }) else { return "There is no folder \(RemoteFolderLook.short(path, home: home)) there." }
            if let known = AereProjects.project(with: url, profileID: profile) { return "That folder is a project already: \(known.name)." }
            var isGit = false
            if case .project = await AgentWorktrees.kind(of: url) { isGit = true }
            folders = [AereProject.Folder(path: path, mode: isGit ? .ownCopy : .inPlace, isGit: isGit)]
        }
        let title = [name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", folders.first?.name ?? ""].first { !$0.isEmpty }
        guard let title else { return "A project needs a name." }
        AereProjects.create(name: title, icon: icon.map { RemoteIn.icon($0) } ?? .stamp(.star, ProjectStampColor.allCases.randomElement() ?? .red), folders: folders,
                            coordinator: agent.flatMap(AgentPaneAgentKind.init(rawValue:)), profileID: profile)
        return nil
    }

    // MARK: A chat outside projects

    static func newChat(_ key: UUID, folder: String?, agent: String?, text: String, setup: RemoteChatSetup? = nil) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Write a message first." }
        guard text.count <= RemoteWire.maxMessageCharacters else { return "That message is too long." }
        guard key != RemoteWire.noProject else { return nil }
        switch RemoteHostChats.find(key) {
        case nil: break
        // It is there already. The same message was only sent again; another one (changed there after the line dropped) is for that chat.
        case .live(let chat)?: return isFirst(text, of: chat) && chat.unsentFromAfar.isEmpty ? nil : RemoteHostActions.write(text, to: chat)
        case .asleep(let saved)?: return await wake(saved, for: text)
        case .saved?: return nil
        }
        var source: AgentPaneChat?
        if let earlier = setup?.goesOnFrom { needed.insert(earlier) }
        defer {
            if let earlier = setup?.goesOnFrom { needed.remove(earlier) }
            // Opened only for this, and its agent couldn't: it sleeps again. (Not one whose copy of the project the next one may need,
            // nor one that still holds a message.)
            if let source, source.hasFailed, source.isOnlyRead, !source.hasMessageWaiting, source.unsentFromAfar.isEmpty, [.none, .sameFolder].contains(source.workplace.mode), let its = ProjectSpaces.controller(of: source), its.chat !== source {
                its.closeChat(source, ask: false, reselect: false)
            }
        }
        if let earlier = setup?.goesOnFrom {
            let (chat, problem) = await opened(earlier)
            guard let chat else { return problem }
            source = chat
        }
        guard let pane = source.flatMap(ProjectSpaces.controller) ?? RemoteHostActions.pane(for: nil) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        let ready = pane.readyChoices
        guard let first = AgentPaneAgentPicking.defaultChoice(ready, last: AgentPaneLastAgent.load()) else { return "No agent is ready on that Mac. Set one up there first." }
        // Never another one than the person picked.
        guard let choice = agent == nil ? first : ready.first(where: { $0.kind.rawValue == agent }) else {
            let kind = agent.flatMap(AgentPaneAgentKind.init(rawValue:)), name = kind.map { AereAgent(kind: $0).displayName } ?? "That agent"
            return kind.map { AgentPaneSignInMemory.load().contains($0) } == true ? "\(name) isn\u{2019}t signed in on that Mac. Sign in there first." : "\(name) isn\u{2019}t set up on that Mac any more."
        }
        let picks = setup?.picks ?? [:], offered = RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: choice.kind), of: choice.kind)
        if let problem = RemoteHostOptions.problem(with: picks, in: offered, agent: choice.displayName) { return problem }
        var place = AgentChatWorkplace.none
        if let source {
            guard !source.isBusy, source.pendingPermission == nil else { return "\(source.choice.displayName) is still at work in that chat. Stop it first, or wait until it is done." }
            place = await AgentPaneController.placeToGoOn(from: source)
            guard source.phase != .closed else { return RemoteHostActions.gone }
        } else if let folder, !folder.isEmpty {
            let path = RemoteFolderLook.whole(folder, home: home), url = URL(fileURLWithPath: path, isDirectory: true)
            guard await offMain({ AgentWorkplaceMemory.isFolder(path) }) else { return "There is no folder \(RemoteFolderLook.short(path, home: home)) there." }
            place = await ProjectSpaces.workplace(for: url, ownCopy: setup?.ownCopy ?? (AgentWorkplaceMemory.mode == .ownCopy))
            AgentWorkplaceMemory.noteRecent(url)
        }
        guard let chat = pane.startChat(choice, workplace: place, shows: false, profileID: source?.profileID) else { return RemoteHostActions.couldNotStart }
        // Nothing went out under its first key yet: it starts with the next turn of the main loop.
        chat.keepGivenKey(key)
        if let source {
            chat.openingNote = (BrowserWindowController.handOffNote(for: source, messageFollows: true), EarlierChats.switchSource + source.choice.displayName)
            EarlierChats.carry(from: source, to: chat)
        }
        _ = chat.takeFromAfar([text])
        // As picked in the box before the agent said what it has: only what it offered last time.
        RemoteHostOptions.setUp(chat, with: picks, from: offered)
        ProjectSpaces.changed()
        return nil
    }

    /// The chat outside projects that another agent goes on from, with what was said in it: one that isn't open here is opened first. Else why not.
    private static func opened(_ key: UUID) async -> (AgentPaneChat?, String?) {
        // Why a look at it couldn't open it a moment ago: a message tries again. (`needed` since `newChat`.)
        if case .failed? = openings[key] { openings[key] = nil }
        let end = Date().addingTimeInterval(30)
        repeat {
            switch RemoteHostChats.find(key) {
            case .live(let chat)? where chat.projectSpaceID == nil:
                if ![.idle, .starting].contains(chat.phase) {
                    guard chat.isUnread else { return (chat, nil) }
                    return (nil, "\(chat.choice.displayName) can\u{2019}t open the earlier chat, so nothing can go on from it.")
                }
            case .asleep(let saved)?:
                open(saved)
                if let why = openProblem(of: key) { return (nil, "The earlier chat can\u{2019}t be opened: \(why)") }
            default: return (nil, RemoteHostActions.gone)
            }
            try? await Task.sleep(for: .milliseconds(100))
        } while Date() < end
        return (nil, "The earlier chat is still being opened. Try again in a moment.")
    }

    private static func isFirst(_ text: String, of chat: AgentPaneChat) -> Bool {
        let said = chat.entries.lazy.compactMap { if case .user(let text, _) = $0.kind, $0.from == nil { text } else { nil } }.first
        return (said ?? chat.personQueue.items.first?.text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == text } ?? !chat.hasFailed
    }

    /// A chat that isn't open here any more, for a message to it: its agent brings it back.
    static func wake(_ saved: AgentPaneLastChat, for text: String) async -> String? {
        guard let pane = RemoteHostActions.pane(for: nil) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        // Opened meanwhile, by a look at it from there (`open`) or by the person here.
        if case .live(let chat) = RemoteHostChats.find(saved.wireKey) { return RemoteHostActions.write(text, to: chat) }
        guard !AgentPaneController.all.contains(where: { $0.chatHolding(saved.sessionID) != nil }) else { return "That chat is being opened. Try again in a moment." }
        guard let choice = pane.readyChoices.first(where: { $0.kind == saved.kind }) else { return "\(AereAgent(kind: saved.kind).displayName) isn't set up on that Mac any more." }
        guard let chat = pane.startChat(choice, resume: saved.resume, shows: false, profileID: saved.profileID) else { return RemoteHostActions.couldNotStart }
        _ = chat.takeFromAfar([text])
        return nil
    }

    // MARK: Opening a chat to read it

    /// Being opened, or why it couldn't be.
    private enum Opening { case underWay, failed(String, at: Date) }
    private static var openings: [UUID: Opening] = [:]
    private static var opening = 0
    /// What Aere's own copy says of the ones whose agent couldn't open them, with why (`ChatCopies`): of the last few looked at.
    private static var shown: [UUID: [RemoteEntry]] = [:]
    static func copy(of key: UUID) -> [RemoteEntry]? { shown[key] }
    /// Another agent waits to go on from them.
    private static var needed: Set<UUID> = []
    static func isOpening(_ key: UUID) -> Bool { if case .underWay? = openings[key] { true } else { false } }
    static func openProblem(of key: UUID) -> String? { if case .failed(let why, _)? = openings[key] { why } else { nil } }

    /// Somebody looks at it from afar. As a press on its row here: its agent brings back what was said. Nothing comes forward, no window
    /// opens, and one that can't be opened leaves nothing behind but why.
    static func open(_ saved: AgentPaneLastChat) {
        let key = saved.wireKey
        switch openings[key] {
        case .underWay?: return
        // The line dropped and came back: not an agent more each time.
        case .failed(_, let at)? where Date().timeIntervalSince(at) < 30: return
        default: openings[key] = .underWay
        }
        Task { @MainActor in
            let problem = await start(saved)
            openings[key] = problem.map { .failed($0, at: Date()) }
            RemoteHost.shared.projectsChanged()
        }
    }

    private static func start(_ saved: AgentPaneLastChat) async -> String? {
        let key = saved.wireKey
        /// Not opened, written to, deleted or closed there meanwhile, and somebody still looks, or needs it.
        func isWanted() -> Bool {
            RemoteHostChats.isAsleep(key) && (needed.contains(key) || RemoteHost.shared.connections.contains { $0.watches(key) })
                && !AgentPaneController.all.contains { $0.chatHolding(saved.sessionID) != nil }
        }
        // Someone who goes through the list doesn't start an agent for each row, and never more than two at once.
        repeat { try? await Task.sleep(for: .milliseconds(300)) } while opening >= 2 && isWanted()
        guard isWanted() else { return nil }
        opening += 1
        defer { opening -= 1 }
        guard let pane = RemoteHostActions.pane(for: nil, opensWindow: false) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        guard isWanted() else { return nil }
        // One that isn't signed in, or isn't there any more, still has Aere's copy.
        let copied = ChatCopies.has(key, profile: saved.profileID) ? pane.knownChoices.first { $0.kind == saved.kind } : nil
        guard let choice = pane.readyChoices.first(where: { $0.kind == saved.kind }) ?? copied else { return "\(AereAgent(kind: saved.kind).displayName) isn\u{2019}t set up on that Mac any more." }
        // As `startChat` finds it.
        let profile = saved.profileID ?? AgentChatProfiles.profile(of: saved.sessionID, kind: saved.kind) ?? pane.browser?.currentSpace.profileID
        // A look must not put macOS' Touch ID question on this Mac's screen. A message may: then somebody waits for the answer.
        // (An agent that isn't there reads no key.)
        if saved.kind == .opencode, choice.isAvailable, let profile, await AgentPaneLauncher.readsSavedKeys(profileID: profile), !needed.contains(key) {
            shown[key] = nil
            return "\(RemoteMac.name) asks for Touch ID to open this chat, because a key for it is saved in Aere there. Write a message to open it, and confirm it on that Mac."
        }
        guard isWanted() else { return nil }
        guard let chat = pane.startChat(choice, resume: saved.resume, shows: false, profileID: profile) else { return RemoteHostActions.couldNotStart }
        // It starts with the next turn of the main loop.
        chat.isOnlyRead = true
        let end = Date().addingTimeInterval(60)
        while [.idle, .starting].contains(chat.phase), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        shown[key] = nil
        // Written in, or on this Mac's screen by now: it says itself what went wrong.
        guard case .failed(let why) = chat.phase, chat.isOnlyRead, !chat.hasMessageWaiting, chat.unsentFromAfar.isEmpty, pane.chat !== chat else { return nil }
        if !chat.isUnread {
            // Another agent goes on from it: `newChat` closes it.
            if needed.contains(key) { return nil }
            if shown.count >= 8 { shown = [:] }
            shown[key] = chat.entries.map(RemoteOut.entry)
        }
        openings[key] = .failed(why, at: Date())
        pane.closeChat(chat, ask: false, reselect: false)
        return why
    }

    static func resetForTests() {
        agents = nil
        ready = []
        openings = [:]
        shown = [:]
        opening = 0
        homeOverride = nil
    }
}
