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

    /// Ends `chat` (the person closed it): it leaves the sidebar's Chats, and this window can bring it back with ⇧⌘T.
    static func close(_ chat: AgentPaneChat, in controller: AgentPaneController) {
        if let id = chat.agentSessionID {
            AgentPaneClosedChats.add(id)
            if let saved = AgentPaneRecentChats.load().first(where: { $0.sessionID == id && $0.kind == chat.choice.kind }) {
                controller.browser?.noteClosedAgentChat(saved)
            }
        }
        controller.closeChat(chat, ask: true)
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
            for chat in controller.chats where chat === open || (sessionID != nil && chat.agentSessionID == sessionID) {
                controller.closeChat(chat, ask: false)
            }
        }
        let key = UUID()
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(key) } }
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

    /// Aere forgets the chat, and asks its agent to delete it.
    static func finish(_ key: UUID) {
        guard let entry = pending.removeValue(forKey: key) else { return }
        entry.timer?.cancel()
        guard let sessionID = entry.sessionID else { return ProjectSpaces.changed() }
        deleted.insert(sessionID)
        AgentPaneRecentChats.forget { $0.sessionID == sessionID && $0.kind == entry.kind }
        AgentPaneClosedChats.remove(sessionID)
        // Opened again in the meantime (it can't be, from Aere's lists): it ends here too.
        for controller in AgentPaneController.all {
            for chat in controller.chats where chat.agentSessionID == sessionID { controller.closeChat(chat, ask: false) }
        }
        ProjectSpaces.changed()
        let window = entry.window
        let name = agentName(entry.kind)
        let task = Task { @MainActor in
            let outcome = await deleteFromAgent(entry.kind, sessionID: sessionID, profileID: entry.profileID)
            lastOutcome = outcome
            let line: String? = switch outcome {
            case .deleted: nil
            case .unsupported: "Deleted from Aere. \(name) can't delete chats, so it keeps its own copy."
            case .failed(let why): "Deleted from Aere, but \(name) couldn't delete its own copy: \(why)"
            }
            if let line, let window, !window.isClosingWindow { window.rootView.pageNotice.show(line, kind: .info) }
        }
        agentDeletes.append(task)
    }

    // MARK: The agent's own delete

    enum Outcome: Equatable {
        case deleted
        /// The agent has no delete of its own (it keeps the session).
        case unsupported
        /// One plain clause.
        case failed(String)
    }

    /// (Tests) Replaces asking the agent.
    static var testAgentDelete: ((AgentPaneAgentKind, String) async -> Outcome)?
    /// (Tests) What the last delete got from the agent, and the deletes still asking.
    private(set) static var lastOutcome: Outcome?
    private static var agentDeletes: [Task<Void, Never>] = []

    static func waitForAgentDeletes() async {
        while let task = agentDeletes.first {
            await task.value
            agentDeletes.removeFirst()
        }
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
            return .failed(AgentPaneChat.reopenReason(error, agent: agentName(kind)))
        }
        defer { Task { await client.close() } }
        do {
            let info = try await client.start()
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
        agentDeletes = []
        testAgentDelete = nil
    }
}
