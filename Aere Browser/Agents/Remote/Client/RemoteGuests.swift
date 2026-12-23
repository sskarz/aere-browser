//
//  RemoteGuests.swift
//  Aere Browser
//
//  (Your Machines, step 4b, 2026-12-23) Agents of another Mac's projects in this Mac's browser. The other Mac only asks
//  (`RemoteHostBrowsers`); everything is decided and done here, by an ordinary agent session for each of its chats: tabs of
//  their own marked as an agent's, with cookies of their own that go with the chat, a question for every site, the hard blocks,
//  the activity log. Whether that Mac may ask at all is the person's setting for it: Never, Ask (at first) or Always.
//
//  An address means the other Mac wherever it says "localhost", and nothing is made ready for one before the person said yes.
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
    /// One question for a Mac at a time, whatever its chats want.
    private var asking: [UUID: Task<AgentGrantAnswer?, Never>] = [:]
    private var refusals: [UUID: (count: Int, until: Date)] = [:]
    /// The ports of its Mac a chat opened pages at.
    private var ports: [Guest: Set<Int>] = [:]
    /// Chats with a step that was stopped while others went on: its question may still be up.
    private var strays: Set<Guest> = []
    /// Tabs a chat's steps are opening right now.
    private var coming: [Guest: Int] = [:]
    /// The site the person allowed on the first card, by its address on its own Mac, until it has one here.
    private var answers: [AgentSessionID: String] = [:]
    private var goodbyes: [UUID: DispatchWorkItem] = [:]
    private var observer: UUID?

    static let maxSteps = 16
    static let maxGuests = 8
    static let maxTabs = 10
    /// Servers of its Mac one chat may show pages of. Each takes a port here.
    static let maxPorts = 8
    /// After a no, the person isn't asked about that Mac for this long, whichever chat tries. Twice as long after each further no,
    /// an hour at most.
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
        if use == .never {
            // In words that say why. The end of the offer alone would sound like a lost connection.
            for (id, step) in steps where step.guest.machine == machine { say(.failure(Self.notHere), id, to: machine) }
            end(machine)
        }
        refusals[machine] = nil
        offer(to: machine)
    }

    /// Tells that Mac whether its agents may ask. Said after every connection too.
    func offer(to machine: UUID) {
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
            if self.strays.contains(guest) { self.dropped(guest) }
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
        dropped(step.guest)
        followWaits()
    }

    func chatEnded(_ chat: UUID, on machine: UUID) {
        let guest = Guest(machine: machine, chat: chat)
        drop { $0 == guest }
        close(guest)
    }

    /// Connected again: its tabs stay, except the ones of chats that ended meanwhile (`keep`, which comes in a moment).
    func lineIsBack(_ machine: UUID) {
        goodbyes.removeValue(forKey: machine)?.cancel()
        offer(to: machine)
    }

    func keep(only chats: [UUID], on machine: UUID) {
        for guest in sessions.keys where guest.machine == machine && !chats.contains(guest.chat) { chatEnded(guest.chat, on: machine) }
    }

    /// The connection dropped: what was under way ends, the tabs wait a while for it to come back.
    func lineEnded(_ machine: UUID) {
        drop { $0.machine == machine }
        for guest in opening.keys where guest.machine == machine { close(guest) }
        // A question one of their pages asked by itself: nobody there is waiting for it now.
        for (guest, session) in sessions where guest.machine == machine { AgentSafety.shared?.presenter.cancel(session: session) }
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
    }

    private func drop(_ isMeant: (Guest) -> Bool) {
        for (id, step) in steps where isMeant(step.guest) {
            steps[id] = nil
            step.work.cancel()
            dropped(step.guest)
        }
        followWaits()
    }

    /// A step nobody waits for was taken out. With the last one of a chat its question goes, about this Mac or about a site.
    private func dropped(_ guest: Guest) {
        guard let session = sessions[guest] else { return }
        guard !steps.values.contains(where: { $0.guest == guest }) else { strays.insert(guest); return }
        strays.remove(guest)
        if opening[guest] != nil { close(guest) } else { AgentSafety.shared?.presenter.cancel(session: session) }
    }

    private func close(_ guest: Guest) {
        ports[guest] = nil
        strays.remove(guest)
        guard let session = sessions.removeValue(forKey: guest) else { return }
        answers[session] = nil
        AgentSessionManager.shared.closeSession(session)
    }

    // MARK: One step

    private static let notHere = AgentError.make(.notAllowed, "The user doesn't let agents of this Mac use the browser there.",
                                                 "Leave out \"on\" to use your own browser session.")
    private static let refused = AgentError.make(.notAllowed, "The user didn't allow it there.",
                                                 "Leave out \"on\" to use your own browser session. Don't ask again unless the user wants it.")
    private static let unanswered = AgentError.make(.notAllowed, "The user was asked there and didn't answer.",
                                                    "Leave out \"on\" to use your own browser session, or try again when the user is there.")
    private static let withdrawn = AgentError.make(.noSession, "The question to the user was withdrawn.", "Try again if you still need it.")

    private func perform(_ text: String, for guest: Guest, agent: String) async throws -> (AgentToolResult, Bool) {
        guard var step = try? JSONDecoder().decode(AgentStep.self, from: Data(text.utf8)) else {
            throw AgentError.make(.unsupported, "The Aere there doesn't know this command.", "Ask the user to update Aere on both Macs.")
        }
        // Each step on its own, also one that then waits for an answer another one asked for.
        try check(step)
        let url = try step.tool == .navigate ? destination(step.url, for: guest.machine) : nil
        if opening[guest] == nil, session(of: guest) == nil {
            if step.tool == .tabs { return (.tabs([]), false) }
            guard url != nil else { throw AgentError.make(.noSuchTab, "This chat has no tab there yet.", "Call navigate with a url first.") }
        }
        let session = try await session(for: guest, agent: agent, opening: url)
        try Task.checkCancellation()
        if let url {
            if step.newTab == true, session.liveTabs.count + coming[guest, default: 0] >= Self.maxTabs { throw Self.tooManyTabs }
            coming[guest, default: 0] += 1
        }
        defer { if url != nil, let count = coming[guest] { coming[guest] = count > 1 ? count - 1 : nil } }
        if let url { step.url = try await address(url, for: guest, session: session) }
        try Task.checkCancellation()
        let result = try await session.perform(step)
        return (result, session.mayReadWithoutAsking(step.newTab == true ? nil : step.tab))
    }

    private static let tooManyTabs = AgentError.make(.unsupported, "This chat has \(maxTabs) tabs open there, the most it can have.",
                                                     "Go on in one of them: navigate without newTab, or with its tab.")

    /// What the person has open or visited is theirs.
    private func check(_ step: AgentStep) throws {
        guard !step.tool.isUserContext, step.steps?.contains(where: { $0.tool.isUserContext }) != true else {
            throw AgentError.make(.blocked, "What the user has open or visited there isn't shown to agents of another Mac.", "Open the page you need with navigate.")
        }
    }

    /// The page meant by `text`, by the address it has on `machine`, if it may be asked for at all.
    private func destination(_ text: String?, for machine: UUID) throws -> URL {
        guard let url = text.flatMap({ URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }), url.scheme != nil else {
            throw AgentError.make(.invalidArguments, "\"\(text ?? "")\" isn't an address.", "Pass a full http(s) address.")
        }
        // A page of its own by the address it has here.
        if RemotePages.shared.site(of: url)?.machine == machine { return url }
        if case .problem(let words) = RemotePages.shared.check(url, from: machine) { throw AgentError.make(.unsupported, words) }
        guard !RemotePort.isLoopback(url) || RemotePort.local(url) != nil else {
            throw AgentError.make(.blocked, "That address would be the user's other Mac itself.", "For a site of this Mac, use http://localhost and its port.")
        }
        if let reason = AgentHardBlocks.reason(for: url), !AgentHardBlocks.isCheckout(url) {
            throw AgentError.make(.blocked, "Agents can't open this page: \(reason).", "Ask the user to open it themselves.")
        }
        return url
    }

    /// The address `url` has here. Its site gets a port now if it has none.
    private func address(_ url: URL, for guest: Guest, session: AgentSession) async throws -> String {
        guard RemotePages.shared.site(of: url)?.machine != guest.machine, let port = RemotePort.local(url) else { return url.absoluteString }
        guard mayOpen(port, for: session.id) else {
            throw AgentError.make(.unsupported, "This chat shows pages of \(Self.maxPorts) servers there already.", "Use one of those.")
        }
        switch await RemotePages.shared.open(url, from: guest.machine) {
        case .open(let moved):
            // The answer on the first card was about this page.
            if let asked = answers[session.id], asked == AgentOrigin.string(of: url), let origin = AgentOrigin.string(of: moved) {
                answers[session.id] = nil
                AgentSafety.shared?.allowGuest(origin, session: session)
            }
            return moved.absoluteString
        case .problem(let words): throw AgentError.make(.unsupported, words)
        case .asItIs: return url.absoluteString
        }
    }

    /// Whether the chat behind `session` may have one more server of its Mac here (counted from now on), also where a link or a
    /// redirect leads. True for this Mac's own agents.
    func mayOpen(_ port: Int, for session: AgentSessionID) -> Bool {
        guard let guest = sessions.first(where: { $0.value == session })?.key else { return true }
        guard ports[guest]?.contains(port) == true || (ports[guest]?.count ?? 0) < Self.maxPorts else { return false }
        ports[guest, default: []].insert(port)
        return true
    }

    private func session(of guest: Guest) -> AgentSession? { sessions[guest].flatMap { AgentSessionManager.shared.sessions[$0] } }

    private func session(for guest: Guest, agent: String, opening url: URL?) async throws -> AgentSession {
        if let task = opening[guest] { return try await task.value }
        if let session = session(of: guest) { return session }
        guard let url else { throw AgentError.make(.noSuchTab, "This chat has no tab there yet.", "Call navigate with a url first.") }
        let task = Task { @MainActor in
            defer { self.opening[guest] = nil }
            return try await self.open(guest, agent: agent, toOpen: url)
        }
        opening[guest] = task
        return try await task.value
    }

    /// Asks the person, unless they said Always, and opens the chat's session.
    private func open(_ guest: Guest, agent: String, toOpen url: URL) async throws -> AgentSession {
        let machine = guest.machine
        // Another chat's question is up: its answer may be Always, or a no for that Mac.
        while let other = asking[machine] { _ = await other.value }
        // Stopped before it began: nobody is there for the answer.
        guard steps.values.contains(where: { $0.guest == guest }) else { throw CancellationError() }
        let use = use(of: machine)
        guard use != .never, let name = RemoteMachines.shared.machine(machine)?.name, let safety = AgentSafety.shared else { throw Self.notHere }
        if use == .ask, let refusal = refusals[machine], refusal.until > Date() { throw Self.refused }
        let manager = AgentSessionManager.shared
        guard sessions.filter({ $0.key.machine == machine && manager.sessions[$0.value] != nil }).count < Self.maxGuests else {
            throw AgentError.make(.unsupported, "Too many chats use the browser there already.", "Leave out \"on\" to use your own browser session.")
        }
        let cleaned = AgentBridgeText.cleaned(agent, limit: 40)
        // Unverified: it is never offered a tab of the person's.
        let who = AgentIdentity(displayName: "\(cleaned.isEmpty ? "An agent" : cleaned) on \(name)", clientID: "machine:\(machine.uuidString.lowercased())",
                                kind: .mcp, version: nil, isUnverified: true)
        let session = try manager.openGuestSession(for: who, of: machine, homeWindow: Self.window(for: machine))
        sessions[guest] = session.id
        if use == .ask {
            let question = Task { @MainActor in
                let answer = await safety.askForMachine(name, toOpen: url, session: session)
                // Before the next chat's question, which may not be needed any more.
                if !session.isClosed { self.note(answer, about: machine) }
                self.asking[machine] = nil
                self.followWaits()
                return answer
            }
            asking[machine] = question
            let answer = await question.value
            // Whatever ended the session meanwhile (the connection, the chat there, the switch) has taken the card down too.
            guard !session.isClosed, self.use(of: machine) != .never else { throw Self.withdrawn }
            guard case .allow = answer else {
                close(guest)
                throw answer == nil ? Self.unanswered : Self.refused
            }
            if RemotePort.local(url) != nil, RemotePages.shared.site(of: url) == nil {
                // Its site has no port here yet (`address`).
                answers[session.id] = AgentOrigin.string(of: url)
            } else if let origin = AgentOrigin.string(of: url) {
                safety.allowGuest(origin, session: session)
            }
        }
        guard await RemoteGuestShield.shared.prepare(for: machine), !session.isClosed else {
            close(guest)
            throw AgentError.make(.internalError, "The browser there couldn't get ready.", "Try again.")
        }
        return session
    }

    private func note(_ answer: AgentGrantAnswer?, about machine: UUID) {
        switch answer {
        case .allow(_, let scope):
            refusals[machine] = nil
            if scope == .folder { set(.always, for: machine) }
        case .deny:
            let count = min((refusals[machine]?.count ?? 0) + 1, 7)
            refusals[machine] = (count, Date().addingTimeInterval(min(Self.quietTime * pow(2, Double(count - 1)), 3_600)))
        case nil: break  // nobody was there, which isn't a no
        }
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
            // Before a chat has its session it can only wait for the answer another one asked for.
            let waits = sessions[step.guest].map { AgentUserWait.shared.isWaiting([AgentUserWait.key(session: $0)]) } ?? (opening[step.guest] != nil && asking[step.guest.machine] != nil)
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
        refusals = [:]
        RemoteGuestShield.shared.resetForTests()
        Self.quietTime = 60
        Self.patience = 600
    }
}

extension AgentSafety {
    /// (Your Machines, step 4b) The first page an agent of another Mac opens here: one card for the browser and for that site
    /// (`allowGuest`). "Always allow" is for the Mac, not for the site. Nil: nobody answered.
    func askForMachine(_ name: String, toOpen url: URL, session: AgentSession) async -> AgentGrantAnswer? {
        guard isEnabled, let origin = AgentOrigin.string(of: url) else { return .deny }
        let question = AgentGrantQuestion.machine(origin: origin, name: name), task = session.taskID
        let answer = await presenter.askPerson(question, session: session)
        let isAllowed = answer != nil && answer != .deny && !session.isClosed && session.taskID == task
        writeAudit(session: session, tool: .navigate, origin: origin, action: Self.cardText(question), decision: "asked:\(answer?.auditWord ?? "no answer")",
                   scope: isAllowed ? .session : nil)
        return isAllowed || answer == nil ? answer : .deny
    }

    /// The site of that card, until the chat ends.
    func allowGuest(_ origin: String, session: AgentSession) {
        grants.add(origin: origin, level: .act, scope: .session, session: session)
        strictRefreshIfNeeded(session)
    }

    /// Why a page of another Mac's agent can't have `url`, whatever was allowed. "localhost" is that Mac's: its own sites have
    /// ports here (`RemotePages`), everything else at this Mac's own address is this Mac's. Nil: go on as for any agent.
    func guestRefusal(_ url: URL, isFrame: Bool = false, isPopup: Bool = false, session: any AgentSessionContext) -> String? {
        guard let machine = session.guestOf else { return nil }
        if RemotePort.isLoopback(url), RemotePages.shared.site(of: url)?.machine != machine {
            return "that address is the user's other Mac itself, which is off limits"
        }
        // A frame loads without a question. One from the network this Mac is in would show a router's page, say.
        if isFrame, RemotePort.isNearby(url),
           AgentOrigin.string(of: url).flatMap({ grants.coverage(origin: $0, needed: .read, session: session) }) == nil {
            return "a frame of a device in the user's network needs their OK: open its address with navigate"
        }
        if isPopup, let own = session as? AgentSession, own.liveTabs.count >= RemoteGuests.maxTabs { return "this chat has too many tabs open there" }
        return nil
    }
}
