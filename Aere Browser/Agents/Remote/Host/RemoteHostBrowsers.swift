//
//  RemoteHostBrowsers.swift
//  Aere Browser
//
//  (Your Machines, step 4b, 2026-12-23) An agent of a project here uses the browser of the person's other Mac ("on": "MacBook Pro"
//  in `browser_act` and `browser_script`), so that they see the page where they sit. Each step goes over the line and is done
//  there by an ordinary agent session of that Aere (`RemoteGuests`): the question, the sites, the hard blocks and the activity log
//  are that Mac's own, and nothing decided here can widen them.
//

import AereAgentKit
import Foundation

@MainActor
final class RemoteHostBrowsers {
    static let shared = RemoteHostBrowsers()

    private struct Call {
        var device: String
        weak var connection: RemoteHostConnection?
        var session: AgentSessionID
        var resume: (Result<(result: AgentToolResult, mayRead: Bool), Error>) -> Void
        /// The person there is being asked: the agent's time limit leaves it out.
        var wait: UUID?
    }
    private var calls: [String: Call] = [:]
    /// The chats that used a browser over there, by their session: that Mac is told when one ends.
    private var used: [AgentSessionID: (chat: UUID, devices: Set<String>)] = [:]
    private var observer: NSObjectProtocol?
    private var watch: Task<Void, Never>?
    /// A Mac says something every half minute (`RemoteMachineLink.beat`): one that is silent for longer is gone.
    static var silence: TimeInterval = 75

    private init() {}

    // MARK: Which browsers there are

    private var isOpen: Bool { AereSettings.shared.agentsEnabled && RemoteHost.shared.isSharing }

    /// The Macs that were let in. A phone has no browser for the agents.
    var macs: [RemoteAllowedDevice] { RemoteHost.shared.devices.filter { !$0.isPhone } }

    /// What the tools of a chat offer (`AgentMCPServer.toolDefinitions`): the names of the Macs that were let in, connected now or
    /// not, because a chat keeps the tools it got first. Only a project's chats: only those are known over there.
    func names(for session: AgentSessionID?) -> [String] {
        guard isOpen, let session, ProjectSpaces.chat(withSession: session)?.projectSpaceID != nil else { return [] }
        return macs.map(\.name)
    }

    private func connection(of device: String) -> RemoteHostConnection? {
        RemoteHost.shared.connections.last { $0.device == device && $0.offersBrowser }
    }

    /// The browser called `name`, for the chat whose own session is `own`. Throws in words for the agent.
    func handle(on name: String, for own: any AgentSessionHandle) throws -> any AgentSessionHandle {
        let name = RemoteNames.cleaned(name)
        func isCalled(_ other: String) -> Bool { other.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if isCalled(RemoteMac.name) { return own }
        guard isOpen, let chat = ProjectSpaces.chat(withSession: own.id), chat.projectSpaceID != nil else {
            throw AgentError.make(.unsupported, "This chat can't use another Mac's browser.", "Leave out \"on\" to use your own.")
        }
        let devices = macs
        let fitting = devices.filter { isCalled($0.name) }
        let near = fitting.isEmpty ? devices.filter { $0.name.localizedCaseInsensitiveContains(name) } : fitting
        let ready = devices.filter { connection(of: $0.id) != nil }
        guard let device = near.first(where: { connection(of: $0.id) != nil }) ?? near.first, fitting.count > 0 || near.count == 1 else {
            throw AgentError.make(.unsupported, "The user has no Mac called \"\(name)\" here.",
                                  ready.isEmpty ? "None is connected now. Leave out \"on\" to use your own browser session."
                                      : "Connected now: \(ready.map(\.name).joined(separator: ", ")).")
        }
        guard connection(of: device.id) != nil else { throw Self.away(device.name) }
        return RemoteBrowserHandle(own: own, chat: chat.projectKey, device: device.id, name: device.name)
    }

    private static func away(_ name: String) -> AgentError {
        AgentError.make(.unsupported, "\(name) isn't connected now, or doesn't let agents of this Mac use its browser.",
                        "Leave out \"on\" to use your own browser session, or ask the user to open Aere there.")
    }

    // MARK: Steps

    fileprivate func perform(_ step: AgentStep, by handle: RemoteBrowserHandle) async throws -> (result: AgentToolResult, mayRead: Bool) {
        try Task.checkCancellation()
        guard isOpen, let connection = connection(of: handle.device) else { throw Self.away(handle.name) }
        guard let text = (try? JSONEncoder().encode(step)).map({ String(decoding: $0, as: UTF8.self) }), text.utf8.count < RemoteWire.maxChatBytes else {
            throw AgentError.make(.invalidArguments, "That is too much for one step.", "Send less text at a time.")
        }
        follow()
        used[handle.id, default: (handle.chat, [])].devices.insert(handle.device)
        let id = UUID().uuidString
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                calls[id] = Call(device: handle.device, connection: connection, session: handle.id) { continuation.resume(with: $0) }
                connection.send(.browse(id: id, chat: handle.chat, agent: handle.agent.displayName, step: text))
                watchForSilence()
            }
        } onCancel: {
            // On the main actor, so after the call is in the list also when it was cancelled before.
            Task { @MainActor in
                guard let call = Self.shared.calls[id] else { return }
                call.connection?.send(.stopBrowsing(id: id))
                Self.shared.finish(id, .failure(AgentError.make(.cancelled, "The call was cancelled.")))
            }
        }
    }

    private func finish(_ id: String, _ answer: Result<(result: AgentToolResult, mayRead: Bool), Error>) {
        guard let call = calls.removeValue(forKey: id) else { return }
        call.wait.map { AgentUserWait.shared.end($0) }
        if calls.isEmpty { watch?.cancel(); watch = nil }
        call.resume(answer)
    }

    /// `device` answered. What it says about a call of another device's counts for nothing.
    func hear(_ request: RemoteRequest, from device: String) {
        switch request {
        case .browseWaits(let id, let waits):
            guard let call = calls[id], call.device == device, (call.wait != nil) != waits else { return }
            if let wait = call.wait {
                AgentUserWait.shared.end(wait)
                calls[id]?.wait = nil
            } else {
                calls[id]?.wait = AgentUserWait.shared.begin(AgentUserWait.key(session: call.session))
            }
        case .browsed(let id, let result, let error, let mayRead):
            guard calls[id]?.device == device else { return }
            if let error {
                let known = try? JSONDecoder().decode(AgentError.self, from: Data(error.utf8))
                return finish(id, .failure(known ?? AgentError.make(.internalError, "The other Mac couldn't do that.")))
            }
            guard let result = result.flatMap({ try? JSONDecoder().decode(AgentToolResult.self, from: Data($0.utf8)) }) else {
                return finish(id, .failure(AgentError.make(.internalError, "The other Mac answered with something this Aere doesn't know.",
                                                           "Ask the user to update Aere on both Macs.")))
            }
            finish(id, .success((result, mayRead)))
        default: break
        }
    }

    /// `connection` is gone, or its Mac doesn't offer its browser any more: nobody waits for it in vain.
    func ended(_ connection: RemoteHostConnection) {
        for (id, call) in calls where call.connection == nil || call.connection === connection {
            let name = RemoteHost.shared.devices.first { $0.id == call.device }?.name ?? "That Mac"
            finish(id, .failure(AgentError.make(.noSession, "\(name) isn't connected any more, so nobody knows whether this was done.",
                                                "Leave out \"on\" to go on in your own browser session, or try again later.")))
        }
    }

    private func watchForSilence() {
        guard watch == nil else { return }
        watch = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.calls.isEmpty {
                for connection in self.calls.values.compactMap(\.connection) where Date().timeIntervalSince(connection.lastHeard) > Self.silence {
                    self.ended(connection)
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: The end of a chat

    private func follow() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AgentSessionDirectory.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RemoteHostBrowsers.shared.sessionsChanged() }
        }
    }

    /// A chat may have ended, or this Aere started again, while `connection`'s Mac was away.
    func sayOpen(to connection: RemoteHostConnection) {
        guard let device = connection.device else { return }
        sessionsChanged()
        connection.send(.browsingOpen(chats: used.values.filter { $0.devices.contains(device) }.map(\.chat)))
    }

    private func sessionsChanged() {
        let open = Set(AgentServices.shared.sessions?.openSessionIDs ?? [])
        for (session, use) in used where !open.contains(session) {
            used[session] = nil
            for connection in RemoteHost.shared.connections where connection.device.map(use.devices.contains) ?? false {
                connection.send(.browsingDone(chat: use.chat))
            }
        }
        guard used.isEmpty, let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
    }

    func resetForTests() {
        for id in calls.keys { finish(id, .failure(CancellationError())) }
        used = [:]
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        Self.silence = 75
    }
}

/// The browser of another Mac in the place of the chat's own session. It has that session's id: to the tools and to a script it
/// is the same chat.
@MainActor
final class RemoteBrowserHandle: AgentSessionHandle {
    let id: AgentSessionID
    let agent: AgentIdentity
    let chat: UUID
    let device: String
    let name: String
    private var mayRead = false

    fileprivate init(own: any AgentSessionHandle, chat: UUID, device: String, name: String) {
        id = own.id
        agent = own.agent
        self.chat = chat
        self.device = device
        self.name = name
    }

    func navigate(_ url: String, tab: AgentTabID?, newTab: Bool) async throws -> AgentActionReply {
        var step = AgentStep(tool: .navigate)
        step.url = url
        step.tab = tab
        step.newTab = newTab
        guard case .reply(let reply) = try await perform(step) else { throw AgentError.make(.internalError, "\(name) didn't say what came of it.") }
        return reply
    }

    func tabs() async throws -> [AgentTabSummary] {
        guard case .tabs(let tabs) = try await perform(AgentStep(tool: .tabs)) else { throw AgentError.make(.internalError, "\(name) didn't list its tabs.") }
        return tabs
    }

    func perform(_ step: AgentStep) async throws -> AgentToolResult {
        let answer = try await RemoteHostBrowsers.shared.perform(step, by: self)
        mayRead = answer.mayRead
        return answer.result
    }

    /// As that Mac said with its last answer.
    func mayReadWithoutAsking(_ tab: AgentTabID?) -> Bool { mayRead }

    /// What the person has in front over there isn't told.
    func openUsersAddress(for tool: AgentTool) async throws -> AgentActionReply? { nil }
}
