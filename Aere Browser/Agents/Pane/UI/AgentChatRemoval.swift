//
//  AgentChatRemoval.swift
//  Aere Browser
//
//  (2026-12-16, "deleting and closing agent chats") The two ways a chat outside projects leaves the Agents side's Chats:
//
//  - Close (⌘W on the chat, "Close Chat" on its row): the chat ends and leaves the sidebar, like a tab. Nothing is deleted:
//    the agent keeps the session, the new chat's Recent list and the agent's own History still offer it, and ⇧⌘T on the
//    Agents side reopens the chats this window closed. `AgentPaneClosedChats` keeps the closed sessions' ids (only ids, as
//    the recent list does); using a chat again takes it off that list.
//  - Delete ("Delete Chat" on its row, ⌫): it goes at once with 8 s to undo, as everything does. Aere asks first only when
//    the delete ends something (`work`): its agent is at work on it, the background included. An open chat is only set aside
//    until the Undo is over (nothing is sent from it meanwhile), so even one its agent couldn't open again comes back as it
//    was. Then Aere forgets it and never lists it again (`AgentDeletedChats`), and the agent deletes it from its own history
//    through its own API, when it has one: ACP `session/delete` (when it advertises `sessionCapabilities.delete`, e.g. Claude Code's adapter) or Codex's
//    `thread/delete`. An agent without one keeps its copy, and the toast says so. Aere never removes an agent's files itself.
//
//  A project's threads and coordinator (`ProjectDeletion`) use the second half: `forget(_:…)` once their Undo is over.
//

import AereAgentKit
import AppKit

/// Sessions the person closed: they leave the Agents side's Chats (the recent rows), nothing else.
@MainActor
enum AgentPaneClosedChats {
    static let defaultsKey = "aere.agentPane.closedChats"
    static let maxKept = AgentPaneRecentChats.maxKept

    static func load() -> [String] {
        AereSettings.shared.defaults.stringArray(forKey: defaultsKey) ?? []
    }

    static func contains(_ sessionID: String) -> Bool { load().contains(sessionID) }

    static func add(_ sessionID: String) {
        guard !sessionID.isEmpty else { return }
        var list = load().filter { $0 != sessionID }
        list.insert(sessionID, at: 0)
        AereSettings.shared.defaults.set(Array(list.prefix(maxKept)), forKey: defaultsKey)
    }

    /// The chat is used again (reopened, saved as the last chat), or deleted.
    static func remove(_ sessionID: String) {
        let list = load()
        guard list.contains(sessionID) else { return }
        AereSettings.shared.defaults.set(list.filter { $0 != sessionID }, forKey: defaultsKey)
    }
}

@MainActor
enum AgentChatRemoval {
    // MARK: What the agents can do

    /// Whether each agent deletes sessions, as it said the last time one of its chats started (also before a relaunch).
    static let deletesKey = "aere.agentPane.deletesSessions"
    /// The agents that said so since launch.
    private static var heardFrom: Set<AgentPaneAgentKind> = []

    static func noteAgent(_ kind: AgentPaneAgentKind, deletesSessions: Bool) {
        heardFrom.insert(kind)
        guard self.deletesSessions(kind) != deletesSessions else { return }
        var known = AereSettings.shared.defaults.dictionary(forKey: deletesKey) as? [String: Bool] ?? [:]
        known[kind.rawValue] = deletesSessions
        AereSettings.shared.defaults.set(known, forKey: deletesKey)
    }

    /// nil: not known yet.
    static func deletesSessions(_ kind: AgentPaneAgentKind) -> Bool? {
        (AereSettings.shared.defaults.dictionary(forKey: deletesKey) as? [String: Bool])?[kind.rawValue]
    }

    static func agentName(_ kind: AgentPaneAgentKind) -> String { AereAgent(kind: kind).displayName }

    /// The agents of `kinds` that are known to keep their copy.
    static func keepers(_ kinds: some Sequence<AgentPaneAgentKind>) -> Set<AgentPaneAgentKind> {
        Set(kinds).filter { deletesSessions($0) == false }
    }

    /// "Antigravity keeps its own copy." (nil: none of them does, as far as Aere knows.)
    static func keepsCopyLine(_ kinds: some Sequence<AgentPaneAgentKind>) -> String? {
        let names = keepers(kinds).map(agentName).sorted()
        guard let first = names.first else { return nil }
        return names.count == 1 ? "\(first) keeps its own copy." : "\(names.formatted(.list(type: .and))) keep their own copies."
    }

    // MARK: When Undo can't bring it back

    enum Work {
        /// A turn, a question that waits, a message on its way: it stops at once, and Undo can't bring it back.
        case turn
        /// Only something in the background. It runs on while the Undo shows (the chat is only set aside) and ends with it.
        case background

        /// The person who was told of `shown` is asked again.
        func isMore(than shown: Work) -> Bool { self == .turn && shown == .background }
    }

    /// What the agent does in the chat that the delete ends (nil: nothing, so nothing asks first: an open chat is only set
    /// aside until the Undo is over, and comes back as it was).
    static func work(kind: AgentPaneAgentKind, sessionID: String?, open: AgentPaneChat?) -> Work? {
        let chats = openChats(sessionID: sessionID, kind: kind, open: open)
        if chats.contains(where: \.hasTurnAtStake) { return .turn }
        return chats.contains(where: \.worksInBackground) ? .background : nil
    }

    /// The open plain chats a delete ends. A project's thread or coordinator on the same session isn't one of them: it goes
    /// only with its project or thread.
    private static func openChats(sessionID: String?, kind: AgentPaneAgentKind, open: AgentPaneChat?) -> [AgentPaneChat] {
        var found = AgentPaneController.all.flatMap { controller in
            sessionID.map { chats(holding: $0, kind: kind, in: controller) } ?? []
        }.filter { $0.projectSpaceID == nil }
        if let open, open.phase != .closed, !found.contains(where: { $0 === open }) { found.append(open) }
        return found
    }

    /// "Delete “Fix the build”? Claude Code is working on it. Undo brings the chat back, but not this work." and what
    /// happens to the agent's copy when it keeps one.
    static func question(title: String, kind: AgentPaneAgentKind, work: Work = .turn) -> String {
        let shown = AgentAttentionCaption.singleLine(title, limit: 60)
        let first = shown.isEmpty ? "Delete this chat?" : "Delete “\(shown)”?"
        let loss = switch work {
        case .turn: "is working on it. Undo brings the chat back, but not this work."
        case .background: "still runs something in the background for it. That stops when the chat is deleted."
        }
        return "\(first) \(agentName(kind)) \(loss)"
            + (keepsCopyLine([kind]).map { " " + $0 } ?? "")
    }

    /// "Deleted “Fix the build”. Antigravity keeps its own copy."
    static func deletedMessage(title: String, kind: AgentPaneAgentKind) -> String {
        let keeps = keepsCopyLine([kind])
        let shown = AgentAttentionCaption.singleLine(title, limit: keeps == nil ? 48 : 32)
        let first = shown.isEmpty ? "Deleted the chat" : "Deleted “\(shown)”"
        return keeps.map { "\(first). \($0)" } ?? first
    }

    // MARK: Closing

    /// Ends `chat` (the person closed it): it leaves the sidebar's Chats, and `window` (where the person closed it) can
    /// bring it back with ⇧⌘T. `ask`: whether the person is there to say what becomes of uncommitted changes (else they are kept).
    static func close(_ chat: AgentPaneChat, in controller: AgentPaneController, from window: BrowserWindowController?, ask: Bool = true) {
        // (One that couldn't be reopened has no session, only the one it was to reopen.)
        if let id = chat.listedSessionID {
            AgentPaneClosedChats.add(id)
            if let saved = AgentPaneRecentChats.load().first(where: { $0.sessionID == id && $0.kind == chat.listedKind }) {
                window?.noteClosedAgentChat(saved)
            }
        }
        controller.closeChat(chat, ask: ask)
    }

    /// The same for one that isn't open: it leaves the list.
    static func close(_ saved: AgentPaneLastChat, from window: BrowserWindowController?) {
        AgentPaneClosedChats.add(saved.sessionID)
        AgentPaneController.all.forEach { $0.forgetChatOnItsWay(saved.sessionID) }
        window?.noteClosedAgentChat(saved)
        ProjectSpaces.changed()
    }

    /// The chats of `kind` that hold `sessionID`: live on it, or still starting on it (reopening it).
    static func chats(holding sessionID: String, kind: AgentPaneAgentKind, in controller: AgentPaneController) -> [AgentPaneChat] {
        controller.chats.filter { chat in
            chat.listedKind == kind && chat.phase != .closed
                && chat.listedSessionID == sessionID
        }
    }

    /// Whether a project's thread or coordinator keeps `sessionID` (a plain chat reopened from the agent's History can hold
    /// one): deleting it would pull the thread's history out from under the project.
    static func belongsToProject(_ sessionID: String, kind: AgentPaneAgentKind) -> Bool {
        ProjectChatStore.records.values.contains { $0.sessionID == sessionID && $0.kind == kind }
            || AgentPaneController.all.contains { controller in
                chats(holding: sessionID, kind: kind, in: controller).contains { $0.projectSpaceID != nil }
            }
    }

    /// (Review) Whether a chat outside projects has `sessionID`: one under Chats, or one that was deleted and whose Undo still
    /// shows. A project's or thread's delete leaves it its session.
    static func belongsToPlainChat(_ sessionID: String, kind: AgentPaneAgentKind) -> Bool {
        isPending(sessionID, kind: kind)
            || AgentPaneRecentChats.load().contains { $0.spaceID == nil && $0.sessionID == sessionID && $0.kind == kind }
    }

    // MARK: Deleting

    struct Pending {
        var kind: AgentPaneAgentKind
        /// The agent's id of the chat (nil: it never got one, so only the open chat goes).
        var sessionID: String?
        var title: String
        var profileID: UUID?
        /// Its record among the saved chats, for Undo when newer chats push it out meanwhile.
        var saved: AgentPaneLastChat?
        /// The open chats, set aside with their agents still running (Undo puts them back in their windows).
        var aside: [(chat: AgentPaneChat, controller: AgentPaneController)] = []
        /// The toast said already that its agent keeps its copy.
        var saidItKeeps = false
        var timer: DispatchWorkItem?
        weak var window: BrowserWindowController?

        /// The agent's ids of the chat now: one set aside while it was starting has its own only later.
        var sessionIDs: Set<String> {
            Set([sessionID].compactMap { $0 } + aside.compactMap(\.chat.listedSessionID))
        }
    }

    private(set) static var pending: [UUID: Pending] = [:]

    private static func isPending(_ sessionID: String, kind: AgentPaneAgentKind) -> Bool {
        pending.values.contains { $0.kind == kind && $0.sessionIDs.contains(sessionID) }
    }

    /// The chats set aside while their Undo shows (they are in no window, but still have their folders).
    static var chatsAside: [AgentPaneChat] { pending.values.flatMap { $0.aside.map(\.chat) } + testChatsAside }

    /// (Tests without a window) Chats that count as set aside.
    static var testChatsAside: [AgentPaneChat] = []

    /// Deleted, now or before a relaunch (its Undo may still show): no list in Aere has it and nothing opens it.
    static func isGone(_ sessionID: String, kind: AgentPaneAgentKind) -> Bool {
        isPending(sessionID, kind: kind) || AgentDeletedChats.contains(sessionID, kind: kind)
    }

    /// All of those at once, for a list of many chats.
    static var gone: Set<Session> {
        var gone = Set(pending.values.flatMap { entry in entry.sessionIDs.map { Session(kind: entry.kind, id: $0) } })
        for (raw, ids) in AgentDeletedChats.load() {
            guard let kind = AgentPaneAgentKind(rawValue: raw) else { continue }
            gone.formUnion(ids.map { Session(kind: kind, id: $0) })
        }
        return gone
    }

    /// The chat leaves every list and stops now (in every window that has it open); `finish` runs after the Undo time.
    @discardableResult
    static func begin(kind: AgentPaneAgentKind, sessionID: String?, title: String, profileID: UUID?, open: AgentPaneChat?,
                      in window: BrowserWindowController?) -> UUID? {
        if let sessionID, isPending(sessionID, kind: kind) { return nil }
        guard sessionID != nil || open != nil else { return nil }
        if let sessionID { AgentPaneController.all.forEach { $0.forgetChatOnItsWay(sessionID) } }
        let live = openChats(sessionID: sessionID, kind: kind, open: open)
        var saved = AgentPaneRecentChats.load().first { $0.sessionID == sessionID && $0.kind == kind }
        if saved == nil, let sessionID, let chat = live.first(where: \.canBeReopened) {
            saved = AgentPaneLastChat(kind: kind, sessionID: sessionID, cwd: chat.sessionWorkingFolder, title: chat.title)
            saved?.profileID = profileID
            saved?.savedAt = chat.lastUsedAt
            saved?.folders = chat.addedFolders.isEmpty ? nil : chat.addedFolders
        }
        let aside = live.compactMap { chat in ProjectSpaces.controller(of: chat).map { (chat: chat, controller: $0) } }
        for (chat, controller) in aside { controller.setAside(chat) }
        let key = UUID()
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(key, askAgent: true) } }
        pending[key] = Pending(kind: kind, sessionID: sessionID, title: title, profileID: profileID, saved: saved, aside: aside,
                               saidItKeeps: deletesSessions(kind) == false, timer: work, window: window)
        DispatchQueue.main.asyncAfter(deadline: .now() + ItemUndo.seconds, execute: work)
        ProjectSpaces.changed()
        return key
    }

    /// Undo: the chat is back among the Chats, as it was.
    @discardableResult
    static func undo(_ key: UUID) -> Bool {
        guard let entry = pending.removeValue(forKey: key) else { return false }
        entry.timer?.cancel()
        if let saved = entry.saved { AgentPaneRecentChats.putBack(saved) }
        for (chat, controller) in entry.aside { controller.takeBack(chat) }
        ProjectSpaces.changed()
        return true
    }

    /// Aere forgets the chat, and (`askAgent`) asks its agent to delete it. At quit the agent's delete waits for the next
    /// launch (`AgentDeleteQueue`): there is no time to start an agent then.
    static func finish(_ key: UUID, askAgent: Bool) {
        guard let entry = pending.removeValue(forKey: key) else { return }
        entry.timer?.cancel()
        let ids = entry.sessionIDs
        // What it went on from goes with it, but not a chat that was opened from there since (`forget` looks).
        let own = ids.map { Session(kind: entry.kind, id: $0) }
        let earlier = Set(((entry.saved?.sessionsBefore ?? []) + entry.aside.flatMap(\.chat.sessionsBefore)).map { Session(kind: $0.kind, id: $0.id) }).subtracting(own)
        let closing = entry.aside.map(\.chat)
        let folders = Set([entry.saved?.cwd].compactMap { $0 } + closing.compactMap { $0.sessionWorkingFolder ?? $0.resume?.cwd })
        // (2026-12-25) Its folder of its own goes with it, once nothing writes there any more.
        defer {
            if isQuitting {
                foldersToRemoveAtQuit.formUnion(folders)
            } else if closing.isEmpty {
                AgentChatFolders.deleted(folders)
            } else {
                Task { @MainActor in
                    for chat in closing { await chat.waitForAgentToEnd(within: AgentChatProcess.terminateGraceSeconds + 1) }
                    AgentChatFolders.deleted(folders)
                }
            }
        }
        for (chat, controller) in entry.aside {
            // (`forget`, below. A new one that nothing was written in goes as it ends.)
            chat.leavesSessionToDelete = chat.agentSessionID.map(ids.contains) ?? true
            controller.endSetAside(chat)
        }
        guard !ids.isEmpty else { return ProjectSpaces.changed() }
        AgentPaneRecentChats.forget { ids.contains($0.sessionID) && $0.kind == entry.kind }
        // Opened again in the meantime (Aere's lists refuse it; the agent's History can't be reached in time): it ends here.
        for controller in AgentPaneController.all {
            for chat in ids.flatMap({ chats(holding: $0, kind: entry.kind, in: controller) }) where chat.projectSpaceID == nil {
                controller.closeChat(chat, ask: false)
            }
        }
        ProjectSpaces.changed()
        // (Review) A project's thread that holds the same session keeps it: only Aere's plain-chat records go.
        let kept = ids.filter { belongsToProject($0, kind: entry.kind) }
        kept.forEach(AgentPaneClosedChats.remove)
        forget(earlier.union(own).filter { !($0.kind == entry.kind && kept.contains($0.id)) }, profileID: entry.profileID, askAgents: askAgent,
               told: entry.saidItKeeps ? [entry.kind] : [], after: entry.aside.map(\.chat), saved: entry.saved, window: entry.window)
    }

    /// The window's chats end (it closes, Agents are switched off): those set aside in it end too, so their delete is final.
    static func finishSetAside(of controller: AgentPaneController) {
        for (key, entry) in pending where entry.aside.contains(where: { $0.controller === controller }) { finish(key, askAgent: true) }
    }

    /// One of an agent's sessions.
    struct Session: Hashable {
        var kind: AgentPaneAgentKind
        var id: String
    }

    /// The deletes of these sessions are final: Aere remembers never to list them again and asks their agents to delete
    /// their own copies (`askAgents` false, Aere quits: at the next launch). One that another chat still holds stays.
    /// With Agents off none is started: the requests wait until they are on again. `told`: the agents the person was told
    /// keep their copy. `after`: chats whose agents must have ended first. `saved`: the record of the one that is deleted.
    static func forget(_ sessions: some Sequence<Session>, profileID: UUID?, askAgents: Bool, told: Set<AgentPaneAgentKind>,
                       after chats: [AgentPaneChat] = [], saved: AgentPaneLastChat? = nil, window: BrowserWindowController?) {
        let gone = Set(sessions).filter { session in
            !session.id.isEmpty && !belongsToProject(session.id, kind: session.kind) && !belongsToPlainChat(session.id, kind: session.kind)
                && !AgentPaneController.all.contains { !Self.chats(holding: session.id, kind: session.kind, in: $0).isEmpty }
        }
        for session in gone {
            AgentDeletedChats.add(session.id, kind: session.kind)
            AgentChatNames.set(nil, of: session.id, kind: session.kind)
            AgentChatModes.set(nil, of: session.id, kind: session.kind)
            AgentChatProfiles.set(nil, of: session.id, kind: session.kind)
            if session.kind == .codex { AgentChatMacs.set(nil, of: session.id) }
            AgentPaneClosedChats.remove(session.id)
            AgentPaneDrafts.forgetClosed(session.id, kind: session.kind)
        }
        // (One that another machine started has the key it got there.)
        let keys = gone.map { ArtifactCards.chatKey($0.kind, sessionID: $0.id) } + chats.filter { chat in
            chat.projectSpaceID == nil && chat.listedSessionID.map { gone.contains(Session(kind: chat.listedKind, id: $0)) } ?? false
        }.map(\.projectKey) + [saved].compactMap { $0 }.filter { gone.contains(Session(kind: $0.kind, id: $0.sessionID)) }.map(\.wireKey)
        // The chat that went on from one of them has its key now.
        let others = Set(AgentPaneRecentChats.load().map(\.wireKey))
        let unused = keys.filter { !others.contains($0) }
        AgentPaneMediaDesk.forget(unused)
        EarlierChats.forget(unused)
        ChatCopies.forget(unused)
        // An agent that said since launch that it can't isn't started for nothing.
        let requests = gone.filter { !(heardFrom.contains($0.kind) && deletesSessions($0.kind) == false) }
            .map { AgentDeleteQueue.Request(kind: $0.kind, sessionID: $0.id, profileID: profileID) }
        guard !requests.isEmpty else {
            let untold = Set(gone.map(\.kind)).subtracting(told)
            if let line = keepsCopyLine(untold) { say("Deleted from Aere. \(line)", in: window) }
            return
        }
        AgentDeleteQueue.add(requests)
        if askAgents, !isQuitting, AereSettings.shared.agentsEnabled { askToDelete(requests, told: told, after: chats, window: window) }
    }

    private static func say(_ line: String, in window: BrowserWindowController?) {
        guard let window, !window.isClosingWindow else { return }
        window.rootView.pageNotice.show(line, kind: .info)
    }

    /// Asks the agents (each starts once, whatever the number of its chats), then says in `window` what they couldn't do.
    private static func askToDelete(_ requests: [AgentDeleteQueue.Request], told: Set<AgentPaneAgentKind>, after chats: [AgentPaneChat],
                                    window: BrowserWindowController?) {
        let key = UUID()
        agentDeletes[key] = Task { @MainActor [weak window] in
            defer { ended(key) }
            for chat in chats { await chat.waitForAgentToEnd(within: AgentChatProcess.terminateGraceSeconds + 1) }
            let lines = await ask(requests).compactMap { line(for: $0, told: told) }
            if !lines.isEmpty { say("Deleted from Aere. " + lines.joined(separator: " "), in: window) }
        }
    }

    /// What the person is told about one agent's answers (nil: nothing they don't know).
    static func line(for answer: Answer, told: Set<AgentPaneAgentKind>) -> String? {
        let name = agentName(answer.kind)
        let failure = answer.outcomes.first { if case .failed = $0 { true } else { false } }
        if answer.gaveUp {
            return "\(name) couldn't start to delete its own copy, so it keeps it."
        } else if answer.outcomes.contains(.failedToStart) {
            return "\(name) couldn't start to delete its own copy. Aere asks it again the next time you open Aere."
        } else if case .failed(let why)? = failure {
            return "\(name) couldn't delete its own copy: \(why)"
        } else if answer.outcomes.contains(.unsupported), !told.contains(answer.kind) {
            return "\(name) can't delete chats, so it keeps its own copy."
        }
        return nil
    }

    /// One agent's answers in a round. `gaveUp`: it couldn't start for the last time, so the requests were dropped.
    struct Answer {
        var kind: AgentPaneAgentKind
        var outcomes: [Outcome]
        var gaveUp = false
    }

    /// How many times an agent that couldn't start to delete is asked in all (once a launch at most).
    static let startTries = 3

    /// One agent at a time; what is done (or can't be) leaves the queue. A failure to start is tried again at the next
    /// launch, `startTries` times in all; for a profile that is gone once only (its keys won't come back, the agent's own
    /// sign-in may do). Agents switched off meanwhile: the rest waits, and that counts as no try.
    private static func ask(_ requests: [AgentDeleteQueue.Request]) async -> [Answer] {
        var answers: [Answer] = []
        var left = requests
        while let first = left.first, AereSettings.shared.agentsEnabled {
            let group = left.filter { $0.kind == first.kind && $0.profileID == first.profileID }
            left.removeAll { $0.kind == first.kind && $0.profileID == first.profileID }
            let outcomes = await deleteFromAgent(first.kind, sessionIDs: group.map(\.sessionID), profileID: first.profileID)
            lastOutcome = outcomes.last
            var answer = Answer(kind: first.kind, outcomes: outcomes)
            for (request, outcome) in zip(group, outcomes) {
                switch outcome {
                case .waiting:
                    break
                case .failedToStart:
                    let tries = AgentDeleteQueue.tried(request)
                    if tries >= startTries || request.profileID.map(profileExists) == false {
                        AgentDeleteQueue.remove(request)
                        answer.gaveUp = true
                    }
                case .deleted, .unsupported, .failed:
                    AgentDeleteQueue.remove(request)
                }
            }
            answers.append(answer)
        }
        return answers
    }

    /// Quit: every delete still in its Undo time is final now (Aere forgets the chats; the agents are asked at the next
    /// launch).
    static func finishAllForQuit() {
        isQuitting = true
        for key in Array(pending.keys) { finish(key, askAgent: false) }
    }

    /// The folders of the chats deleted then: called once every agent has ended, so nothing writes there again.
    static func removeFoldersAtQuit() {
        AgentChatFolders.deleted(foldersToRemoveAtQuit)
        foldersToRemoveAtQuit = []
    }

    private static var foldersToRemoveAtQuit: Set<String> = []

    /// Aere ends: nothing starts an agent any more.
    private static var isQuitting = false

    /// (Tests replace it.) Whether the profile is still there; also while the profiles aren't read yet.
    static var profileExists: (UUID) -> Bool = AgentChatRemoval.isProfileThere

    private static func isProfileThere(_ id: UUID) -> Bool {
        AereAppController.shared.workspace.map { $0.profile(id) != nil } ?? true
    }

    /// Launch, or Agents switched on: the agents' deletes that didn't happen yet (Aere quit first, Agents were off, or the
    /// agent couldn't start). One agent at a time (each starts its program).
    static func resumeAgentDeletes() {
        guard AereSettings.shared.agentsEnabled else { return }
        // (Review) Agents off and on again before the last round ended: what it left waiting goes right after it.
        guard agentDeletes.isEmpty else { return resumesAgain = true }
        let owed = AgentDeleteQueue.load()
        guard !owed.isEmpty else { return }
        let key = UUID()
        agentDeletes[key] = Task { @MainActor in
            defer { ended(key) }
            // Only the last try is said (once): before it, nothing changed that the person was told.
            let lines = await ask(owed).filter(\.gaveUp).compactMap { line(for: $0, told: []) }
            if !lines.isEmpty { say(lines.joined(separator: " "), in: AereAppController.shared.currentBrowser) }
        }
    }

    private static var resumesAgain = false

    private static func ended(_ key: UUID) {
        agentDeletes[key] = nil
        guard resumesAgain, agentDeletes.isEmpty, !isQuitting else { return }
        resumesAgain = false
        resumeAgentDeletes()
    }

    // MARK: The agent's own delete

    enum Outcome: Equatable {
        case deleted
        /// The agent has no delete of its own (it keeps the session).
        case unsupported
        /// The agent answered with an error (one plain clause).
        case failed(String)
        /// The agent's program couldn't be started (not installed, signed out): tried again at the next launches.
        case failedToStart
        /// Agents were switched off before it was asked.
        case waiting
    }

    /// (Tests) Replaces asking the agent.
    static var testAgentDelete: ((AgentPaneAgentKind, String) async -> Outcome)?
    /// (Tests) What the last delete got from the agent, and the deletes still asking.
    private(set) static var lastOutcome: Outcome?
    private static var agentDeletes: [UUID: Task<Void, Never>] = [:]

    static func waitForAgentDeletes() async {
        while let task = agentDeletes.values.first { await task.value }
    }

    /// Starts the agent's program on its own (no session of its own, no folder), asks it to delete the sessions through its
    /// own API, and ends it. One answer for each, in order.
    static func deleteFromAgent(_ kind: AgentPaneAgentKind, sessionIDs: [String], profileID: UUID?) async -> [Outcome] {
        func all(_ outcome: Outcome) -> [Outcome] { sessionIDs.map { _ in outcome } }
        if let testAgentDelete {
            var outcomes: [Outcome] = []
            for id in sessionIDs { outcomes.append(await testAgentDelete(kind, id)) }
            return outcomes
        }
        // (Review) Every step takes a while, and Agents may be off by then: nothing more is started or asked, and what failed
        // because of it isn't the agent's answer.
        var isOff: Bool { !AereSettings.shared.agentsEnabled }
        guard let launcher = AgentPaneServices.launcher else { return all(.failed("Aere can't start agents in this build.")) }
        _ = await launcher.choices()  // the launch plan needs the agent list
        guard !isOff else { return all(.waiting) }
        let client: any AgentChatClient
        do {
            client = try launcher.makeClient(for: kind, model: nil, projectFolder: nil, profileID: profileID)
        } catch {
            return all(isOff ? .waiting : .failedToStart)
        }
        defer { Task { await client.close() } }
        let info: AgentChatAgentInfo
        do {
            info = try await client.startForSessions()
        } catch {
            return all(isOff ? .waiting : .failedToStart)
        }
        guard !isOff else { return all(.waiting) }
        noteAgent(kind, deletesSessions: info.canDeleteSessions)
        guard info.canDeleteSessions else { return all(.unsupported) }
        var outcomes: [Outcome] = []
        for id in sessionIDs {
            guard !isOff else { outcomes.append(.waiting); continue }
            do {
                try await client.deleteSession(id)
                outcomes.append(.deleted)
            } catch {
                if AgentPaneChat.isMissingSession(error), !"\(error)".lowercased().contains("method") {
                    outcomes.append(.deleted)  // it has no such chat (any more)
                } else if case .protocolError(let why)? = error as? AgentChatError, why.lowercased().contains("can't delete") {
                    noteAgent(kind, deletesSessions: false)
                    outcomes.append(.unsupported)
                } else if isOff {
                    outcomes.append(.waiting)
                } else {
                    outcomes.append(.failed(AgentPaneChat.reopenReason(error, agent: agentName(kind))))
                }
            }
        }
        return outcomes
    }

    static func resetForTests() {
        for entry in pending.values { entry.timer?.cancel() }
        pending = [:]
        isQuitting = false
        heardFrom = []
        AereSettings.shared.defaults.removeObject(forKey: deletesKey)
        AgentDeletedChats.clear()
        AgentChatNames.clear()
        AgentChatModes.clear()
        AgentChatProfiles.clear()
        AgentChatMacs.clear()
        lastOutcome = nil
        agentDeletes = [:]
        resumesAgain = false
        testAgentDelete = nil
        testChatsAside = []
        profileExists = isProfileThere
        AgentDeleteQueue.clear()
    }
}

/// (2026-12-16, review) Deletes an agent still owes (Aere quit during the Undo time, or the agent couldn't start): the
/// agent, the session id and the profile whose keys start it; nothing else. Tried again at the next launch.
@MainActor
enum AgentDeleteQueue {
    nonisolated struct Request: Codable, Equatable, Sendable {
        var kind: AgentPaneAgentKind
        var sessionID: String
        var profileID: UUID?
        /// How many times its agent couldn't start to delete it (nil: none).
        var failedStarts: Int?

        init(kind: AgentPaneAgentKind, sessionID: String, profileID: UUID?) {
            self.kind = kind
            self.sessionID = sessionID
            self.profileID = profileID
        }

        /// The same delete, however often it was tried.
        func isSame(_ other: Request) -> Bool { kind == other.kind && sessionID == other.sessionID && profileID == other.profileID }
    }

    static let defaultsKey = "aere.agentPane.agentDeletesOwed"
    static let maxKept = 300

    static func load() -> [Request] {
        guard let data = AereSettings.shared.defaults.data(forKey: defaultsKey), data.count <= 64 * 1024 else { return [] }
        return (try? JSONDecoder().decode([Request].self, from: data)) ?? []
    }

    static func add(_ requests: [Request]) {
        save(requests + load().filter { old in !requests.contains { $0.isSame(old) } })
    }

    static func remove(_ request: Request) {
        let list = load()
        if list.contains(where: { $0.isSame(request) }) { save(list.filter { !$0.isSame(request) }) }
    }

    /// One more failed start of `request`'s agent; how many there were in all.
    @discardableResult
    static func tried(_ request: Request) -> Int {
        var list = load()
        guard let index = list.firstIndex(where: { $0.isSame(request) }) else { return (request.failedStarts ?? 0) + 1 }
        let tries = (list[index].failedStarts ?? 0) + 1
        list[index].failedStarts = tries
        save(list)
        return tries
    }

    static func clear() { AereSettings.shared.defaults.removeObject(forKey: defaultsKey) }

    private static func save(_ list: [Request]) {
        guard let data = try? JSONEncoder().encode(Array(list.prefix(maxKept))) else { return }
        AereSettings.shared.defaults.set(data, forKey: defaultsKey)
    }
}
