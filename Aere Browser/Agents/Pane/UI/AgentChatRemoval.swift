//
//  AgentChatRemoval.swift
//  Aere Browser
//
//  (2026-12-16, "deleting and closing agent chats") The two ways a chat outside projects leaves the Agents side's Chats:
//
//  - Close (⌘W on the chat, the strip's ×, "Close Chat" on its row): the chat ends and leaves the sidebar, like a tab.
//    Nothing is deleted: the agent keeps the session, the new chat's Recent list and the agent's own History still
//    offer it, and ⇧⌘T on the Agents side reopens the chats this window closed. `AgentPaneClosedChats` keeps the closed
//    sessions' ids (only ids, as the recent list does); using a chat again takes it off that list.
//  - Delete ("Delete Chat…" on its row): an in-place confirm, then the row goes at once with 8 s to undo (as deleting a
//    thread does). Then Aere forgets it, and the agent deletes it from its own history through its own API, when it
//    has one: ACP `session/delete` (when it advertises `sessionCapabilities.delete`, e.g. Claude Code's adapter) or
//    Codex's `thread/delete`. An agent without one keeps its copy, and the window says so. Aere never removes an
//    agent's files itself.
//

import AereAgentKit
import AppKit

/// Sessions the person closed: they leave the Agents side's Chats (the recent rows), nothing else.
@MainActor
enum AgentPaneClosedChats {
    static let defaultsKey = "aere.agentPane.closedChats"
    static let maxKept = 200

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

    /// Whether each agent deleted sessions the last time one of its chats started (nil: not known yet).
    private(set) static var deletes: [AgentPaneAgentKind: Bool] = [:]

    static func noteAgent(_ kind: AgentPaneAgentKind, deletesSessions: Bool) { deletes[kind] = deletesSessions }

    static func agentName(_ kind: AgentPaneAgentKind) -> String { AereAgent(kind: kind).displayName }

    /// "Delete “Fix the build”? Claude Code deletes it from its own history too." The second sentence says what
    /// happens to the agent's copy, as far as Aere knows.
    static func question(title: String, kind: AgentPaneAgentKind) -> String {
        let name = agentName(kind)
        let shown = AgentAttentionCaption.singleLine(title, limit: 60)
        let first = shown.isEmpty ? "Delete this chat?" : "Delete “\(shown)”?"
        switch deletes[kind] {
        case true?: return first + " \(name) deletes it from its own history too."
        case false?: return first + " It goes from Aere; \(name) can't delete chats, so it keeps its own copy."
        case nil: return first + " It goes from Aere, and from \(name)'s own history if \(name) allows that."
        }
    }

    // MARK: Closing

    /// Ends `chat` (the person closed it): it leaves the sidebar's Chats, and `window` (where the person closed it) can
    /// bring it back with ⇧⌘T.
    static func close(_ chat: AgentPaneChat, in controller: AgentPaneController, from window: BrowserWindowController?) {
        if let id = chat.agentSessionID {
            AgentPaneClosedChats.add(id)
            if let saved = AgentPaneRecentChats.load().first(where: { $0.sessionID == id && $0.kind == chat.choice.kind }) {
                window?.noteClosedAgentChat(saved)
            }
        }
        controller.closeChat(chat, ask: true)
    }

    /// The chats of `kind` that hold `sessionID`: live on it, or still starting on it (reopening it).
    static func chats(holding sessionID: String, kind: AgentPaneAgentKind, in controller: AgentPaneController) -> [AgentPaneChat] {
        controller.chats.filter { chat in
            chat.choice.kind == kind && chat.phase != .closed
                && (chat.agentSessionID == sessionID || (chat.agentSessionID == nil && chat.resume?.id == sessionID))
        }
    }

    /// Whether a project's thread or coordinator keeps `sessionID` (a plain chat reopened from the agent's History can hold
    /// one): deleting it would pull the thread's history out from under the project.
    static func belongsToProject(_ sessionID: String, kind: AgentPaneAgentKind) -> Bool {
        ProjectChatStore.records.values.contains { $0.sessionID == sessionID && $0.kind == kind }
    }

    /// Whether Undo can bring the chat back: the agent can reopen it (it is among the saved chats).
    static func canBringBack(sessionID: String?, kind: AgentPaneAgentKind) -> Bool {
        guard let sessionID else { return false }
        return AgentPaneRecentChats.load().contains { $0.sessionID == sessionID && $0.kind == kind }
    }

    // MARK: Deleting

    struct Pending {
        var kind: AgentPaneAgentKind
        /// The agent's id of the chat (nil: it never got one, so only the open chat goes).
        var sessionID: String?
        var title: String
        var profileID: UUID?
        var timer: DispatchWorkItem?
        weak var window: BrowserWindowController?
    }

    private(set) static var pending: [UUID: Pending] = [:]
    /// Sessions deleted since launch (⇧⌘T never brings one back).
    private(set) static var deleted: Set<String> = []
    static var undoSeconds: TimeInterval { ProjectDeletion.undoSeconds }

    static func isPending(_ sessionID: String) -> Bool { pending.values.contains { $0.sessionID == sessionID } }
    static func wasDeleted(_ sessionID: String) -> Bool { deleted.contains(sessionID) || isPending(sessionID) }

    /// The chat leaves every list and stops now (in every window that has it open); `finish` runs after the Undo time.
    @discardableResult
    static func begin(kind: AgentPaneAgentKind, sessionID: String?, title: String, profileID: UUID?, open: AgentPaneChat?,
                      in window: BrowserWindowController?) -> UUID? {
        if let sessionID, isPending(sessionID) { return nil }
        guard sessionID != nil || open != nil else { return nil }
        for controller in AgentPaneController.all {
            var closing = sessionID.map { chats(holding: $0, kind: kind, in: controller) } ?? []
            if let open, controller.chats.contains(where: { $0 === open }), !closing.contains(where: { $0 === open }) { closing.append(open) }
            for chat in closing { controller.closeChat(chat, ask: false) }
        }
        let key = UUID()
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(key, askAgent: true) } }
        pending[key] = Pending(kind: kind, sessionID: sessionID, title: title, profileID: profileID, timer: work, window: window)
        DispatchQueue.main.asyncAfter(deadline: .now() + undoSeconds, execute: work)
        ProjectSpaces.changed()
        return key
    }

    /// Undo: the chat is back among the Chats (asleep: pressing it reopens it where it left off).
    @discardableResult
    static func undo(_ key: UUID) -> Bool {
        guard let entry = pending.removeValue(forKey: key) else { return false }
        entry.timer?.cancel()
        ProjectSpaces.changed()
        return true
    }

    /// Aere forgets the chat, and (`askAgent`) asks its agent to delete it. At quit the agent's delete waits for the next
    /// launch (`AgentDeleteQueue`): there is no time to start an agent then.
    static func finish(_ key: UUID, askAgent: Bool) {
        guard let entry = pending.removeValue(forKey: key) else { return }
        entry.timer?.cancel()
        guard let sessionID = entry.sessionID else { return ProjectSpaces.changed() }
        deleted.insert(sessionID)
        AgentPaneRecentChats.forget { $0.sessionID == sessionID && $0.kind == entry.kind }
        AgentPaneClosedChats.remove(sessionID)
        // Opened again in the meantime (Aere's lists refuse it; the agent's History can't be reached in time): it ends here.
        for controller in AgentPaneController.all {
            for chat in chats(holding: sessionID, kind: entry.kind, in: controller) { controller.closeChat(chat, ask: false) }
        }
        ProjectSpaces.changed()
        // (Review) A project's thread that holds the same session keeps it: only Aere's plain-chat records go.
        guard !belongsToProject(sessionID, kind: entry.kind) else { return }
        let request = AgentDeleteQueue.Request(kind: entry.kind, sessionID: sessionID, profileID: entry.profileID)
        AgentDeleteQueue.add(request)
        guard askAgent else { return }
        askAgentToDelete(request, window: entry.window)
    }

    /// Asks the agent, then says in `window` what it couldn't do.
    private static func askAgentToDelete(_ request: AgentDeleteQueue.Request, window: BrowserWindowController?) {
        let name = agentName(request.kind)
        let key = UUID()
        let task = Task { @MainActor [weak window] in
            defer { agentDeletes[key] = nil }
            let outcome = await deleteFromAgent(request.kind, sessionID: request.sessionID, profileID: request.profileID)
            lastOutcome = outcome
            // Done (or the agent can't): nothing to try again at the next launch. A failure is tried again then.
            if outcome != .failedToStart { AgentDeleteQueue.remove(request) }
            let line: String? = switch outcome {
            case .deleted: nil
            case .unsupported: "Deleted from Aere. \(name) can't delete chats, so it keeps its own copy."
            case .failed(let why): "Deleted from Aere, but \(name) couldn't delete its own copy: \(why)"
            case .failedToStart: "Deleted from Aere. \(name) couldn't start to delete its own copy; Aere tries again next time it opens."
            }
            if let line, let window, !window.isClosingWindow { window.rootView.pageNotice.show(line, kind: .info) }
        }
        agentDeletes[key] = task
    }

    /// Quit: every delete still in its Undo time is final now (Aere forgets the chats; the agents are asked at the next
    /// launch).
    static func finishAllForQuit() {
        for key in Array(pending.keys) { finish(key, askAgent: false) }
    }

    /// Launch: the agents' deletes that didn't happen last time (Aere quit first, or the agent couldn't start).
    /// One at a time (each starts an agent's program), ten at most per launch.
    static func resumeAgentDeletes() {
        guard AereSettings.shared.agentsEnabled, agentDeletes.isEmpty else { return }
        let owed = Array(AgentDeleteQueue.load().prefix(10))
        guard !owed.isEmpty else { return }
        let key = UUID()
        agentDeletes[key] = Task { @MainActor in
            defer { agentDeletes[key] = nil }
            for request in owed {
                let outcome = await deleteFromAgent(request.kind, sessionID: request.sessionID, profileID: request.profileID)
                if outcome != .failedToStart { AgentDeleteQueue.remove(request) }
            }
        }
    }

    // MARK: The agent's own delete

    enum Outcome: Equatable {
        case deleted
        /// The agent has no delete of its own (it keeps the session).
        case unsupported
        /// The agent answered with an error (one plain clause).
        case failed(String)
        /// The agent's program couldn't be started (not installed, signed out): tried again at the next launch.
        case failedToStart
    }

    /// (Tests) Replaces asking the agent.
    static var testAgentDelete: ((AgentPaneAgentKind, String) async -> Outcome)?
    /// (Tests) What the last delete got from the agent, and the deletes still asking.
    private(set) static var lastOutcome: Outcome?
    private static var agentDeletes: [UUID: Task<Void, Never>] = [:]

    static func waitForAgentDeletes() async {
        while let task = agentDeletes.values.first { await task.value }
    }

    /// Starts the agent's program on its own (no session of its own, no folder), asks it to delete `sessionID` through
    /// its own API, and ends it.
    static func deleteFromAgent(_ kind: AgentPaneAgentKind, sessionID: String, profileID: UUID?) async -> Outcome {
        if let testAgentDelete { return await testAgentDelete(kind, sessionID) }
        guard let launcher = AgentPaneServices.launcher else { return .failed("Aere can't start agents in this build.") }
        _ = await launcher.choices()  // the launch plan needs the agent list
        let client: any AgentChatClient
        do {
            client = try launcher.makeClient(for: kind, model: nil, projectFolder: nil, profileID: profileID)
        } catch {
            return .failedToStart
        }
        defer { Task { await client.close() } }
        let info: AgentChatAgentInfo
        do {
            info = try await client.start()
        } catch {
            return .failedToStart
        }
        do {
            noteAgent(kind, deletesSessions: info.canDeleteSessions)
            guard info.canDeleteSessions else { return .unsupported }
            try await client.deleteSession(sessionID)
            return .deleted
        } catch {
            if case .protocolError(let why)? = error as? AgentChatError, why.lowercased().contains("can't delete") {
                noteAgent(kind, deletesSessions: false)
                return .unsupported
            }
            return .failed(AgentPaneChat.reopenReason(error, agent: agentName(kind)))
        }
    }

    static func resetForTests() {
        for entry in pending.values { entry.timer?.cancel() }
        pending = [:]
        deleted = []
        deletes = [:]
        lastOutcome = nil
        agentDeletes = [:]
        testAgentDelete = nil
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
    }

    static let defaultsKey = "aere.agentPane.agentDeletesOwed"
    static let maxKept = 50

    static func load() -> [Request] {
        guard let data = AereSettings.shared.defaults.data(forKey: defaultsKey), data.count <= 64 * 1024 else { return [] }
        return (try? JSONDecoder().decode([Request].self, from: data)) ?? []
    }

    static func add(_ request: Request) {
        save([request] + load().filter { $0 != request })
    }

    static func remove(_ request: Request) {
        let list = load()
        if list.contains(request) { save(list.filter { $0 != request }) }
    }

    static func clear() { AereSettings.shared.defaults.removeObject(forKey: defaultsKey) }

    private static func save(_ list: [Request]) {
        guard let data = try? JSONEncoder().encode(Array(list.prefix(maxKept))) else { return }
        AereSettings.shared.defaults.set(data, forKey: defaultsKey)
    }
}
