//
//  RemoteGuests.swift
//  Aere Browser
//
//  (Your Machines, step 4b, 2026-12-23) Agents of another Mac's projects in this Mac's browser. The other Mac only asks
//  (`RemoteHostBrowsers`); everything is decided and done here, by an ordinary agent session for each of its chats: tabs of
//  their own marked as an agent's, the Agent profile's data and never the person's, a question for every site, the hard blocks,
//  the activity log. Whether that Mac may ask at all is the person's setting for it: Never, Ask (at first) or Always.
//

import AereAgentKit
import Foundation

@MainActor
final class RemoteGuests {
    static let shared = RemoteGuests()

    /// Settings ▸ Your Machines, for each Mac.
    enum Use: String, CaseIterable {
        case ask, always, never

        var title: String {
            switch self {
            case .ask: "Ask each time"
            case .always: "Always"
            case .never: "Never"
            }
        }
    }

    /// A chat there: it gets one session here. The Mac is the one whose key was checked, not a name.
    private struct Guest: Hashable {
        var machine: UUID
        var chat: UUID
    }

    private struct Step {
        var guest: Guest
        var work: Task<Void, Never>
        /// That Mac was told that the person here is being asked.
        var waits = false
    }

    private var steps: [String: Step] = [:]
    private var sessions: [Guest: AgentSessionID] = [:]
    /// The first step of a chat asks; the ones that come meanwhile wait for the same answer.
    private var opening: [Guest: Task<AgentSession, Error>] = [:]
    private var refusedAt: [Guest: Date] = [:]
    private var goodbyes: [UUID: DispatchWorkItem] = [:]
    private var observer: UUID?

    static let maxSteps = 16
    static let maxGuests = 8
    /// After a no, the same chat isn't asked about again for this long, however often its agent tries.
    static var quietTime: TimeInterval = 60
    /// How long its tabs wait for a Mac whose connection dropped (as long as that Mac keeps what was missed, `RemoteHost.streamLifetime`).
    static var patience: TimeInterval = 600

    private init() {}

    // MARK: The setting

    func use(of machine: UUID) -> Use {
        guard let machine = RemoteMachines.shared.machine(machine) else { return .never }
        return machine.browserUse.flatMap(Use.init) ?? .ask
    }

    func set(_ use: Use, for machine: UUID) {
        RemoteMachines.shared.update(machine) { $0.browserUse = use == .ask ? nil : use.rawValue }
        if use == .never { end(machine) }
        offer(to: machine)
    }

    /// Tells that Mac whether its agents may ask. Said after every connection too.
    func offer(to machine: UUID) {
        goodbyes.removeValue(forKey: machine)?.cancel()
        RemoteMachines.shared.link(machine)?.say(.offersBrowser(use(of: machine) != .never))
    }

    // MARK: What that Mac says

    func browse(_ id: String, chat: UUID, agent: String, step: String, from machine: UUID) {
        guard id.count <= 100, steps[id] == nil else { return }
        guard use(of: machine) != .never else { return say(.failure(Self.notHere), id, to: machine) }
        guard steps.values.filter({ $0.guest.machine == machine }).count < Self.maxSteps else {
            return say(.failure(AgentError.make(.unsupported, "Too much is going on at once in the browser there.", "Wait for the other calls, then try again.")), id, to: machine)
        }
        let guest = Guest(machine: machine, chat: chat)
        let work = Task { @MainActor [weak self] in
            guard let self else { return }
            let answer: Result<(AgentToolResult, Bool), Error>
            do { answer = .success(try await self.perform(step, for: guest, agent: agent)) } catch { answer = .failure(error) }
            // Stopped meanwhile: nobody waits for it.
            guard self.steps.removeValue(forKey: id) != nil else { return }
            self.followWaits()
            self.say(answer, id, to: machine)
        }
        steps[id] = Step(guest: guest, work: work)
        followWaits()
    }

    func stop(_ id: String, from machine: UUID) {
        guard let step = steps[id], step.guest.machine == machine else { return }
        steps[id] = nil
        step.work.cancel()
        // Its question goes too, unless another step waits for the answer.
        if opening[step.guest] != nil, !steps.values.contains(where: { $0.guest == step.guest }) { close(step.guest) }
        followWaits()
    }

    func chatEnded(_ chat: UUID, on machine: UUID) {
        let guest = Guest(machine: machine, chat: chat)
        drop { $0 == guest }
        close(guest)
        refusedAt[guest] = nil
    }

    /// The connection dropped: what was under way ends, the tabs wait a while for it to come back.
    func lineEnded(_ machine: UUID) {
        drop { $0.machine == machine }
        for guest in opening.keys where guest.machine == machine { close(guest) }
        guard sessions.keys.contains(where: { $0.machine == machine }), goodbyes[machine] == nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.end(machine) } }
        goodbyes[machine] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience, execute: work)
    }

    /// That Mac was taken off the list, or may not use this browser any more.
    func end(_ machine: UUID) {
        goodbyes.removeValue(forKey: machine)?.cancel()
        drop { $0.machine == machine }
        for guest in sessions.keys where guest.machine == machine { close(guest) }
        refusedAt = refusedAt.filter { $0.key.machine != machine }
    }

    private func drop(_ isMeant: (Guest) -> Bool) {
        for (id, step) in steps where isMeant(step.guest) {
            steps[id] = nil
            step.work.cancel()
        }
        followWaits()
    }

    private func close(_ guest: Guest) {
        guard let session = sessions.removeValue(forKey: guest) else { return }
        AgentSessionManager.shared.closeSession(session)
    }

    // MARK: One step

    private static let notHere = AgentError.make(.notAllowed, "The user doesn't let agents of this Mac use the browser there.",
                                                 "Leave out \"on\" to use your own browser session.")
    private static let refused = AgentError.make(.notAllowed, "The user didn't allow it there.",
                                                 "Leave out \"on\" to use your own browser session. Don't ask again unless the user wants it.")

    private func perform(_ text: String, for guest: Guest, agent: String) async throws -> (AgentToolResult, Bool) {
        guard let asked = try? JSONDecoder().decode(AgentStep.self, from: Data(text.utf8)) else {
            throw AgentError.make(.unsupported, "The Aere there doesn't know this command.", "Ask the user to update Aere on both Macs.")
        }
        let step = try await fitted(asked, for: guest.machine)
        if step.tool == .tabs, opening[guest] == nil, sessions[guest] == nil { return (.tabs([]), false) }
        let session = try await session(for: guest, agent: agent, first: step)
        try Task.checkCancellation()
        let result = try await session.perform(step)
        return (result, session.mayReadWithoutAsking(step.newTab == true ? nil : step.tab))
    }

    /// `step` as it is meant on this Mac: "localhost" is the other one (`RemotePages`), and what the person has open or visited
    /// is theirs.
    private func fitted(_ step: AgentStep, for machine: UUID) async throws -> AgentStep {
        guard !step.tool.isUserContext else {
            throw AgentError.make(.blocked, "What the user has open or visited there isn't shown to agents of another Mac.", "Open the page you need with navigate.")
        }
        var step = step
        if let url = step.url { step.url = try await address(url, for: machine) }
        if let inner = step.steps {
            var fittedSteps: [AgentStep] = []
            for one in inner { fittedSteps.append(try await fitted(one, for: machine)) }
            step.steps = fittedSteps
        }
        return step
    }

    private func address(_ text: String, for machine: UUID) async throws -> String {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return text }
        // One of its own sites, by the address it has here.
        if RemotePages.shared.site(of: url)?.machine == machine { return text }
        switch await RemotePages.shared.open(url, from: machine) {
        case .open(let moved): return moved.absoluteString
        case .problem(let words): throw AgentError.make(.unsupported, words)
        case .asItIs:
            guard !RemotePort.isLoopback(url) else {
                throw AgentError.make(.blocked, "That address would be the user's other Mac itself.", "For a site of this Mac, use http://localhost and its port.")
            }
            return text
        }
    }

    private func session(for guest: Guest, agent: String, first step: AgentStep) async throws -> AgentSession {
        if let task = opening[guest] { return try await task.value }
        if let id = sessions[guest], let session = AgentSessionManager.shared.sessions[id] { return session }
        let task = Task { @MainActor in try await self.open(guest, agent: agent, first: step) }
        opening[guest] = task
        defer { opening[guest] = nil }
        return try await task.value
    }

    /// Asks the person, unless they said Always, and opens the chat's session.
    private func open(_ guest: Guest, agent: String, first step: AgentStep) async throws -> AgentSession {
        sessions[guest] = nil
        // Stopped before it began: nobody is there for the answer.
        guard steps.values.contains(where: { $0.guest == guest }) else { throw CancellationError() }
        guard step.tool == .navigate, let url = step.url.flatMap({ URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }), url.scheme != nil else {
            throw AgentError.make(.noSuchTab, "This chat has no tab there yet.", "Call navigate with a url first.")
        }
        if let reason = AgentHardBlocks.reason(for: url) {
            throw AgentError.make(.blocked, "Agents can't open this page: \(reason).", "Ask the user to open it themselves.")
        }
        let use = use(of: guest.machine)
        guard use != .never, let machine = RemoteMachines.shared.machine(guest.machine), let safety = AgentSafety.shared else { throw Self.notHere }
        if use == .ask, let at = refusedAt[guest], Date().timeIntervalSince(at) < Self.quietTime { throw Self.refused }
        let manager = AgentSessionManager.shared
        guard sessions.filter({ $0.key.machine == guest.machine && manager.sessions[$0.value] != nil }).count < Self.maxGuests else {
            throw AgentError.make(.unsupported, "Too many chats use the browser there already.", "Leave out \"on\" to use your own browser session.")
        }
        let name = AgentBridgeText.cleaned(agent, limit: 40)
        // Unverified: it is never offered a tab of the person's.
        let who = AgentIdentity(displayName: "\(name.isEmpty ? "An agent" : name) on \(machine.name)", clientID: "machine:\(guest.machine.uuidString.lowercased())",
                                kind: .mcp, version: nil, isUnverified: true)
        let session = try manager.openGuestSession(for: who, homeWindow: Self.window(for: guest.machine))
        sessions[guest] = session.id
        guard use == .ask else { return session }
        let answer = await safety.askForMachine(machine.name, toOpen: url, session: session)
        // Whatever ended the session meanwhile (the connection, the chat there, the switch) has taken the card down too.
        guard !session.isClosed, self.use(of: guest.machine) != .never else {
            throw AgentError.make(.noSession, "The question to the user was withdrawn.", "Try again if you still need it.")
        }
        guard case .allow(_, let scope) = answer else {
            refusedAt[guest] = Date()
            close(guest)
            throw Self.refused
        }
        refusedAt[guest] = nil
        if scope == .folder { set(.always, for: guest.machine) }
        return session
    }

    /// Where the person looks at that Mac's project, else the front window.
    private static func window(for machine: UUID) -> BrowserWindowController? {
        AereAppController.shared.openBrowserControllers.first { $0.isShowingRemoteProject && $0.remote.open?.machine == machine }
            ?? AgentSessionManager.shared.userBrowser()
    }

    // MARK: Answers

    private func say(_ answer: Result<(AgentToolResult, Bool), Error>, _ id: String, to machine: UUID) {
        guard let link = RemoteMachines.shared.link(machine) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Its own sites by the addresses they have there.
        func text(_ value: some Encodable) -> String? {
            (try? encoder.encode(value)).map { RemotePages.shared.asThere(String(decoding: $0, as: UTF8.self), machine) }
        }
        func failed(_ error: Error) -> RemoteRequest { .browsed(id: id, result: nil, error: text(AgentBridgeFormat.agentError(error)) ?? "{}", mayRead: false) }
        switch answer {
        case .failure(let error): link.say(failed(error))
        case .success((let result, let mayRead)):
            let request = RemoteRequest.browsed(id: id, result: text(result), error: nil, mayRead: mayRead)
            // As text in a line it can at most double.
            let isShort = (text(result)?.utf8.count ?? 0) < RemoteWire.maxLineBytes / 2 - 1_000 || RemoteWire.line(request).count <= RemoteWire.maxLineBytes
            link.say(isShort ? request : failed(AgentError.make(.unsupported, "The answer is too big to send.", "Ask for a part of the page: a ref, or find.")))
        }
    }

    /// The other Mac's agent isn't timed while the person here reads a card.
    private func followWaits() {
        if steps.isEmpty {
            observer.map { AgentUserWait.shared.stopObserving($0) }
            observer = nil
            return
        }
        if observer == nil { observer = AgentUserWait.shared.observe { [weak self] in self?.followWaits() } }
        for (id, step) in steps {
            let waits = sessions[step.guest].map { AgentUserWait.shared.isWaiting([AgentUserWait.key(session: $0)]) } ?? false
            guard waits != step.waits else { continue }
            steps[id]?.waits = waits
            RemoteMachines.shared.link(step.guest.machine)?.say(.browseWaits(id: id, waits))
        }
    }

    func resetForTests() {
        drop { _ in true }
        for guest in sessions.keys { close(guest) }
        goodbyes.values.forEach { $0.cancel() }
        goodbyes = [:]
        refusedAt = [:]
        Self.quietTime = 60
        Self.patience = 600
    }
}

extension AgentSafety {
    /// (Your Machines, step 4b) The first page an agent of another Mac opens here: one card for the browser and for that site,
    /// which the agent may then use until its chat ends. "Always allow" is for the Mac, not for the site.
    func askForMachine(_ name: String, toOpen url: URL, session: AgentSession) async -> AgentGrantAnswer {
        guard isEnabled, let origin = AgentOrigin.string(of: url) else { return .deny }
        let question = AgentGrantQuestion.machine(origin: origin, name: name), task = session.taskID
        let answer = await presenter.ask(question, tab: nil, session: session)
        let isAllowed = answer != .deny && !session.isClosed && session.taskID == task
        writeAudit(session: session, tool: .navigate, origin: origin, action: Self.cardText(question), decision: "asked:\(answer.auditWord)",
                   scope: isAllowed ? .session : nil)
        guard isAllowed else { return .deny }
        grants.add(origin: origin, level: .act, scope: .session, session: session)
        strictRefreshIfNeeded(session)
        return answer
    }
}
