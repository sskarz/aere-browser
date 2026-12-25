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
    private static var isLooking = false

    /// Looks which agents are ready, and says so to every device when that changed.
    static func lookForAgents() async {
        guard !isLooking else { return }
        isLooking = true
        defer { isLooking = false }
        let list = if let override = AgentPaneServices.testChoicesOverride { override } else { await AgentPaneServices.launcher?.choices() ?? [] }
        let now = AgentPaneAgentPicking.ready(list, signedOut: AgentPaneSignInMemory.load()).map { RemoteAgent(kind: $0.kind.rawValue, name: $0.displayName) }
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
            return nil
        }
    }

    private static func add(_ folder: String, name: String?, agent: String?, icon: String?) async -> String? {
        var folders: [AereProject.Folder] = []
        let typed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        // Where a project here is made: the profile of the window the person used last.
        let app = AereAppController.shared
        guard let profile = (app.currentBrowser?.currentSpace ?? app.browserControllers.first { !$0.isIncognito }?.currentSpace)?.profileID
                ?? app.workspace?.profiles.first?.id else { return "Aere has no window open on that Mac." }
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

    static func newChat(_ key: UUID, folder: String?, agent: String?, text: String) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Write a message first." }
        guard text.count <= RemoteWire.maxMessageCharacters else { return "That message is too long." }
        guard key != RemoteWire.noProject, RemoteHostChats.find(key) == nil else { return nil }
        guard let pane = RemoteHostActions.pane(for: nil) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        let ready = pane.readyChoices
        guard let choice = ready.first(where: { $0.kind.rawValue == agent }) ?? AgentPaneAgentPicking.defaultChoice(ready, last: AgentPaneLastAgent.load())
        else { return "No agent is ready on that Mac. Set one up there first." }
        var place = AgentChatWorkplace.none
        if let folder, !folder.isEmpty {
            let path = RemoteFolderLook.whole(folder, home: home), url = URL(fileURLWithPath: path, isDirectory: true)
            guard await offMain({ AgentWorkplaceMemory.isFolder(path) }) else { return "There is no folder \(RemoteFolderLook.short(path, home: home)) there." }
            place = await ProjectSpaces.workplace(for: url, ownCopy: AgentWorkplaceMemory.mode == .ownCopy)
            AgentWorkplaceMemory.noteRecent(url)
        }
        guard let chat = pane.startChat(choice, workplace: place, firstMessage: (text, nil), shows: false) else { return RemoteHostActions.couldNotStart }
        // Nothing went out under its first key yet: it starts with the next turn of the main loop.
        chat.keepGivenKey(key)
        ProjectSpaces.changed()
        return nil
    }

    /// A chat that isn't open here any more, for a message to it: its agent brings it back.
    static func wake(_ saved: AgentPaneLastChat, for text: String) async -> String? {
        guard let pane = RemoteHostActions.pane(for: nil) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        // Opened meanwhile, by a look at it from there (`open`) or by the person here.
        if case .live(let chat) = RemoteHostChats.find(saved.wireKey) { return RemoteHostActions.write(text, to: chat) }
        guard !AgentPaneController.all.contains(where: { $0.chatHolding(saved.sessionID) != nil }) else { return "That chat is being opened. Try again in a moment." }
        guard let choice = pane.readyChoices.first(where: { $0.kind == saved.kind }) else { return "\(AereAgent(kind: saved.kind).displayName) isn't set up on that Mac any more." }
        return pane.startChat(choice, resume: saved.resume, firstMessage: (text, nil), shows: false, profileID: saved.profileID) == nil ? RemoteHostActions.couldNotStart : nil
    }

    /// Being opened, or why it can't be.
    private enum Opening { case underWay, failed(String) }
    private static var openings: [UUID: Opening] = [:]
    static func openProblem(of key: UUID) -> String? { if case .failed(let why)? = openings[key] { why } else { nil } }

    /// Somebody looks at it from afar. As a press on its row here: its agent brings back what was said, and no window comes forward.
    static func open(_ saved: AgentPaneLastChat) {
        let key = saved.wireKey
        if case .underWay? = openings[key] { return }
        openings[key] = .underWay
        Task { @MainActor in
            let problem = await start(saved)
            openings[key] = problem.map { .failed($0) }
            // Those who look at it hear why. (A chat that opens says so itself.)
            if problem != nil { RemoteHost.shared.projectsChanged() }
        }
    }

    private static func start(_ saved: AgentPaneLastChat) async -> String? {
        guard let pane = RemoteHostActions.pane(for: nil) else { return RemoteHostActions.noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        // Opened, deleted or closed there meanwhile.
        guard case .asleep = RemoteHostChats.find(saved.wireKey), !AgentPaneController.all.contains(where: { $0.chatHolding(saved.sessionID) != nil }) else { return nil }
        guard let choice = pane.readyChoices.first(where: { $0.kind == saved.kind }) else { return "\(AereAgent(kind: saved.kind).displayName) isn\u{2019}t set up on that Mac any more." }
        return pane.startChat(choice, resume: saved.resume, shows: false, profileID: saved.profileID) == nil ? RemoteHostActions.couldNotStart : nil
    }

    static func resetForTests() {
        agents = nil
        openings = [:]
        homeOverride = nil
    }
}
