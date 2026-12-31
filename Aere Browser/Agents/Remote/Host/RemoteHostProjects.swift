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
    nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: work()) }
        }
    }

    private static func recentFolders() -> [String] {
        AgentWorkplaceMemory.recentFolders.map(\.path) + AereProjects.allOpen().flatMap { $0.folders.map(\.path) }
    }

    // MARK: Projects

    /// A phone makes, deletes and changes them, and names only folders it is shown, or makes one beside those. The rest is done at this Mac.
    static func changeFromPhone(_ change: RemoteProjectChange) async -> String? {
        let folder: String
        switch change {
        // (Without a folder.)
        case .add(let path, _, _, _, _) where path.allSatisfy(\.isWhitespace): return await self.change(change)
        case .add(let path, _, _, _, _), .folder(_, let path, .add): folder = path
        case .rename, .remove, .mute, .archive, .unarchive, .icon, .newCoordinator, .folder, .part, .agentItem, .disallow, .instruct, .model, .modelEffort, .resetModels, .agentsMay, .agentChange: return await self.change(change)
        case .makeFolder(let path):
            let home = home
            guard await offMain({ RemoteFolderLook.mayMake(path, home: home) }) else { return "Make that folder on the Mac itself." }
            return await self.change(change)
        case .lookForAgents: return RemotePhoneLimits.onlyOnTheMac
        }
        let typed = folder.trimmingCharacters(in: .whitespacesAndNewlines), home = home, recent = recentFolders()
        let isOffered = await offMain { !typed.isEmpty && RemoteFolderLook.isOffered(typed, home: home, recent: recent) }
        guard isOffered else { return "Pick that folder on the Mac itself." }
        return await self.change(change)
    }

    static func change(_ change: RemoteProjectChange) async -> String? {
        switch change {
        case .add(let folder, let name, let agent, let icon, let id): return await add(folder, name: name, agent: agent, icon: icon, id: id)
        case .rename(let id, let name):
            guard RemoteHostChats.isOpen(id) else { return "This project isn\u{2019}t open on that Mac any more." }
            let name = AgentAttentionCaption.singleLine(name, limit: 200)
            guard !name.isEmpty else { return "A project needs a name." }
            AereProjects.edit(id) { $0.name = name }
            return nil
        case .remove(let id):
            guard let summary = await ProjectDeletion.summary(of: id) else { return nil }
            // Its person answered on the other Mac already; copies with work that isn't committed stay.
            _ = ProjectDeletion.begin(summary, keepCopies: true, in: nil)
            return nil
        case .makeFolder(let path):
            let home = home
            return await offMain { RemoteFolderLook.make(path, home: home) }
        case .mute, .archive, .unarchive, .icon, .newCoordinator, .folder, .part, .agentItem, .disallow, .instruct, .model, .modelEffort, .resetModels, .agentsMay, .agentChange: return await RemoteHostProjectSettings.change(change)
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

    private static func add(_ folder: String, name: String?, agent: String?, icon: String?, id: UUID?) async -> String? {
        // (Asked once more after a line that broke.)
        await AereProjects.waitUntilLoaded()
        if let id, AereProjects.isTaken(id) || id == RemoteWire.noProject {
            return AereProjects.allOpen().contains { $0.id == id } ? nil : "That project isn\u{2019}t open on that Mac any more."
        }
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
                            coordinator: agent.flatMap(AgentPaneAgentKind.init(rawValue:)), profileID: profile, id: id ?? UUID())
        return nil
    }

    // MARK: A chat's folders

    /// As in + ▸ Folder here. A phone names only folders it is shown.
    static func change(_ change: RemoteFolderChange, of path: String, inChat key: UUID, isPhone: Bool) async -> String? {
        guard case .live(let chat) = RemoteHostChats.find(key), chat.phase != .closed else { return RemoteHostActions.gone }
        let path = RemoteFolderLook.whole(path, home: home)
        switch change {
        case .add:
            let (folder, problem) = await self.folder(at: path, isPhone: isPhone)
            guard let folder else { return problem }
            guard chat.phase != .closed else { return RemoteHostActions.gone }
            if let project = chat.projectSpaceID.flatMap({ AereProjects.project($0) }), project.folders.contains(where: { folder.isAt($0.url) }) {
                return "\(project.name) has \(folder.name) already."
            }
            if let first = chat.pickedFolder ?? chat.workplace.folder, folder.isAt(first) { return nil }
            AgentWorkplaceMemory.noteRecent(folder.url)
            chat.addFolder(folder)
        case .remove: chat.removeFolder(URL(fileURLWithPath: path, isDirectory: true))
        case .ownCopy(let isOwn): chat.setFolder(URL(fileURLWithPath: path, isDirectory: true), ownCopy: isOwn)
        }
        return nil
    }

    /// One for a chat, or why not. `ownCopy`: nil: as picked here last.
    private static func folder(at typed: String, ownCopy: Bool? = nil, isPhone: Bool) async -> (AgentChatFolder?, String?) {
        let home = home, recent = recentFolders(), path = RemoteFolderLook.whole(typed, home: home), url = URL(fileURLWithPath: path, isDirectory: true)
        guard path != "/" else { return (nil, "A whole disk can\u{2019}t be in a chat.") }
        if isPhone { guard await offMain({ RemoteFolderLook.isOffered(path, home: home, recent: recent) }) else { return (nil, "Pick that folder on the Mac itself.") } }
        guard await offMain({ AgentWorkplaceMemory.isFolder(path) }) else { return (nil, "There is no folder \(RemoteFolderLook.short(path, home: home)) there.") }
        return (await AgentChatFolder.picked(url, ownCopy: ownCopy), nil)
    }

    // MARK: A new chat

    /// Outside projects, or a thread of `project`.
    static func newChat(_ key: UUID, folder: String?, agent: String?, message: AgentPaneAfar, setup: RemoteChatSetup? = nil, project: UUID? = nil, isPhone: Bool = false) async -> String? {
        guard !message.text.isEmpty else { return "Write a message first." }
        guard message.text.count <= RemoteWire.maxMessageCharacters else { return "That message is too long." }
        guard key != RemoteWire.noProject else { return nil }
        switch RemoteHostChats.find(key) {
        case nil: break
        // It is there already. The same message was only sent again; another one (changed there after the line dropped) is for that chat.
        case .live(let chat)?: return isFirst(message, of: chat) && chat.unsentFromAfar.isEmpty ? nil : RemoteHostActions.write(message, to: chat)
        case .asleep(let saved)?: return await wake(saved, for: message)
        // A thread that isn't open here any more.
        case .saved(let record)?:
            let first = record.entries.first { $0.type == "user" }?.text
            // (It doesn't say which files that one had: with some it goes, rather twice than not at all.)
            return message.files.isEmpty && first == String(message.text.prefix(ProjectChatRecord.maxEntryCharacters)) ? nil : await RemoteHostActions.wake(record, for: message)
        }
        var source: AgentPaneChat?
        // (A thread is no other agent's next message.)
        let earlier = project == nil ? setup?.goesOnFrom : nil
        if let earlier { needed.insert(earlier) }
        defer {
            if let earlier { needed.remove(earlier) }
            // Opened only for this, and its agent couldn't: it sleeps again. (Not one whose copy of the project the next one may need,
            // nor one that still holds a message.)
            if let source, source.hasFailed, source.isOnlyRead, !source.hasMessageWaiting, source.unsentFromAfar.isEmpty, [.none, .sameFolder].contains(source.workplace.mode), let its = ProjectSpaces.controller(of: source), its.chat !== source {
                its.closeChat(source, ask: false, reselect: false)
            }
        }
        if let earlier {
            let (chat, problem) = await opened(earlier)
            guard let chat else { return problem }
            source = chat
        }
        guard let pane = source.flatMap(ProjectSpaces.controller) ?? RemoteHostActions.pane(for: project) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        let ready = pane.readyChoices
        guard let first = AgentPaneAgentPicking.defaultChoice(ready, last: AgentPaneLastAgent.load()) else { return "No agent is ready on that Mac. Set one up there first." }
        // Never another one than the person picked, for this thread or for its project's.
        let agent = agent ?? AereProjects.project(project).flatMap { ProjectModels.threadAgent(of: $0) }?.rawValue
        guard let choice = agent == nil ? first : ready.first(where: { $0.kind.rawValue == agent }) else {
            return missing(agent.flatMap(AgentPaneAgentKind.init(rawValue:)))
        }
        if let problem = RemoteHostCommands.problem(with: message, for: choice.kind) { return problem }
        let picks = setup?.picks ?? [:], offered = RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: choice.kind, mustAsk: true), of: choice.kind)
        if let problem = RemoteHostOptions.problem(with: picks, isSure: setup?.isSure == true, in: offered, agent: choice.displayName) { return problem }
        var more: [AgentChatFolder] = []
        // (The one it begins in, and its project's: it works there anyway.)
        let begins = folder.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: RemoteFolderLook.whole($0, home: home), isDirectory: true) }
        let has = [begins].compactMap { $0 } + (AereProjects.project(project)?.folders.map(\.url) ?? [])
        for one in setup?.folders ?? [] {
            let (folder, problem) = await self.folder(at: one.path, ownCopy: one.ownCopy, isPhone: isPhone)
            guard let folder else { return problem }
            if !has.contains(where: folder.isAt), !more.contains(where: { $0.isAt(folder.url) }) { more.append(folder) }
        }
        if let project {
            // As Start on the project's New thread card.
            await ProjectChatStore.waitUntilLoaded()
            guard RemoteHostChats.isOpen(project) else { return RemoteHostActions.noProject }
            switch await ProjectMCPTools.startThread(choice.kind, task: "", in: project, byCoordinator: nil, owner: pane, afar: message, key: key) {
            case .success(let started):
                RemoteHostOptions.setUp(started.chat, with: picks, from: offered)
                more.forEach(started.chat.addFolder)
            case .failure(let refusal): return refusal.text
            }
            return nil
        }
        if let source {
            guard !source.isBusy, source.pendingPermission == nil else { return isAtWork(source) }
            // As picked in the chat's own agent menu here, under the key it has on the phone.
            guard let next = await pane.handOver(source, to: choice, key: key) else { return RemoteHostActions.couldNotStart }
            guard next.takeFromAfar(message) else {
                await pane.goBack(from: next)
                return RemoteHostActions.cantTake
            }
            RemoteHostOptions.setUp(next, with: picks, from: offered)
            more.forEach(next.addFolder)
            return nil
        }
        var place = AgentChatWorkplace.none
        if let folder, !folder.isEmpty {
            let path = RemoteFolderLook.whole(folder, home: home), url = URL(fileURLWithPath: path, isDirectory: true)
            guard await offMain({ AgentWorkplaceMemory.isFolder(path) }) else { return "There is no folder \(RemoteFolderLook.short(path, home: home)) there." }
            place = await ProjectSpaces.workplace(for: url, ownCopy: setup?.ownCopy ?? (AgentWorkplaceMemory.mode == .ownCopy))
            // (One a phone wasn't shown doesn't get into the list of those it may make a project in.)
            let home = home, recent = recentFolders()
            if await offMain({ !isPhone || RemoteFolderLook.isOffered(path, home: home, recent: recent) }) { AgentWorkplaceMemory.noteRecent(url) }
        }
        guard let chat = pane.startChat(choice, workplace: place, shows: false) else { return RemoteHostActions.couldNotStart }
        chat.startWith(more)
        more.forEach { AgentWorkplaceMemory.noteRecent($0.url) }
        // Nothing went out under its first key yet: it starts with the next turn of the main loop.
        chat.keepGivenKey(key)
        guard chat.takeFromAfar(message) else {
            pane.closeChat(chat, ask: false, reselect: false)
            return RemoteHostActions.cantTake
        }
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

    private static func isFirst(_ message: AgentPaneAfar, of chat: AgentPaneChat) -> Bool {
        // (One that took over from another agent shows what was said with that one too.)
        let start = chat.entries.lastIndex { EarlierChats.isNote(from: $0.from) } ?? chat.entries.startIndex
        let said = chat.entries[start...].lazy.compactMap { if case .user(let text, _) = $0.kind, $0.from == nil { AgentPaneAfar(text, files: $0.attachments) } else { nil } }.first
        // (Its files keep the ids they had on the phone: with another photo it is another one, whatever it says.)
        return (said ?? chat.personQueue.items.first.map { AgentPaneAfar($0.text, files: $0.files) }).map { $0.text == message.text && $0.files.map(\.id) == message.files.map(\.id) } ?? !chat.hasFailed
    }

    /// No other agent goes on with it now.
    static func isAtWork(_ chat: AgentPaneChat) -> String { "\(chat.choice.displayName) is still at work in that chat. Stop it first, or wait until it is done." }

    /// Why an agent can't be written to that isn't among the ready ones.
    static func missing(_ kind: AgentPaneAgentKind?) -> String {
        let name = kind.map { AereAgent(kind: $0).displayName } ?? "That agent"
        return kind.map { AgentPaneSignInMemory.load().contains($0) } == true ? "\(name) isn\u{2019}t signed in on that Mac. Sign in there first." : "\(name) isn\u{2019}t set up on that Mac any more."
    }

    /// A chat that isn't open here any more, for a message to it: its agent brings it back.
    static func wake(_ saved: AgentPaneLastChat, for message: AgentPaneAfar) async -> String? {
        if let problem = RemoteHostCommands.problem(with: message, for: saved.kind) { return problem }
        guard let pane = RemoteHostActions.pane(for: nil) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        // Opened meanwhile, by a look at it from there (`open`) or by the person here.
        if case .live(let chat) = RemoteHostChats.find(saved.wireKey) { return RemoteHostActions.write(message, to: chat) }
        guard !AgentPaneController.all.contains(where: { $0.chatHolding(saved.sessionID) != nil }) else { return "That chat is being opened. Try again in a moment." }
        guard let choice = pane.readyChoices.first(where: { $0.kind == saved.kind }) else { return missing(saved.kind) }
        guard let chat = pane.startChat(choice, resume: saved.resume, shows: false, profileID: saved.profileID) else { return RemoteHostActions.couldNotStart }
        guard chat.takeFromAfar(message) else {
            pane.closeChat(chat, ask: false, reselect: false)
            return RemoteHostActions.cantTake
        }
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
    /// The chat goes on: asleep again later, the old copy would take what was said since from a phone that looks at it.
    static func isLive(_ key: UUID) {
        shown[key] = nil
        if case .failed? = openings[key] { openings[key] = nil }
    }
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
        guard let choice = pane.readyChoices.first(where: { $0.kind == saved.kind }) ?? copied else { return missing(saved.kind) }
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
