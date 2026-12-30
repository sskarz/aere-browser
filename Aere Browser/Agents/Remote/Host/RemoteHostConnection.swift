//
//  RemoteHostConnection.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) One device's connection to this Mac: first the handshake (nothing of this Mac is said
//  before the device is allowed), then numbered events out and requests in. It sends the project list, and all of a chat the
//  device looks at followed by its changes.
//

import AereAgentKit
import Foundation

@MainActor
final class RemoteHostConnection {
    /// The device's public key, once it was let in.
    private(set) var device: String?
    private(set) var isPhone = false
    /// The chats on the device's screen.
    private(set) var watched: Set<UUID> = []
    /// Of these it wants only so many of the newest entries.
    private var ends: [UUID: Int] = [:]
    /// The chats a device may look at together (a window shows two).
    static let maxWatched = 8

    /// The agents here may use its browser (`RemoteHostBrowsers`), as far as its person lets them.
    private(set) var offersBrowser = false
    private(set) var lastHeard = Date()

    /// The direct line it came on (`RemoteDirectCenter`). Nil: over SSH.
    private(set) weak var line: RemoteDirectLine?
    let isDirect: Bool
    /// Its handshake was counted (`RemoteHost.mayTry`), so the person may be asked about it.
    var isCounted = false

    private weak var host: RemoteHost?
    private let sendLine: (Data) -> Void
    private let close: () -> Void
    private var handshake: RemoteHostHandshake?
    /// This Mac's key, once it was read from the Keychain.
    private(set) var identity: RemoteIdentity?
    private var early: [Data] = []
    private var isWaiting = false
    private var isEnded = false
    private var number = 0
    private var lastProjects: RemoteProjects?
    /// What this phone was told can be picked, by agent and by chat.
    private var saidOptions: [String: [AgentChatConfigOption]] = [:]
    private var saidComing: Set<String> = []
    /// `RemoteOption.usual` of each agent.
    private var saidUsual: [String: String] = [:]
    private var saidCommands: [String: RemoteHostCommands.Source] = [:]
    /// What it asked about, for each chat it looks at.
    private var artifacts: [UUID: Set<UUID>] = [:]
    /// What it was told that each project has.
    private var saidArtifacts: [UUID: [RemoteArtifactItem]] = [:]
    /// Pictures and artifacts it asked for that are on their way.
    private var lookings = 0
    /// A phone asks for up to 14 at once, those pressed aside, and leaves some behind when it goes to another chat.
    static let maxLookings = 32
    /// And of usage, the same way.
    private var saidUsage: [String: RemoteUsage] = [:]
    private var saidUpdate: RemoteUpdate?
    /// It asked for it, so it hears of every agent, also that there is nothing to say.
    private var askedForUsage: Date?
    /// It asks again every five minutes while somebody looks.
    var looksAtUsage: Bool { askedForUsage.map { Date().timeIntervalSince($0) < 330 } ?? false }
    /// Its page of notes is open there, and what it was told of them.
    private var followsNotes = false
    private var saidNotes: RemoteNotes?
    /// The agent whose plugins and skills are on its screen, and what it was told of them.
    private var followedPlugins: AgentPaneAgentKind?
    private var saidPlugins: RemotePlugins?
    /// Pictures it has, and those that aren't here yet.
    private var saidPictures: Set<String> = []
    private var awaitedPictures: Set<String> = []
    /// The same of its settings page.
    private var followsSettings = false
    private var saidSettings: RemoteAgentSettings?
    /// The project a phone asked last how it is set up, and what was said.
    private var setup: (project: UUID, said: RemoteProjectSettings)?
    /// To go out with the next list.
    private var addresses: [String]?
    /// The sites of this Mac that are open there.
    /// A site of this Mac is open there.
    var showsSites: Bool { ports.count > 0 || siteOpenedAt.map { ProcessInfo.processInfo.systemUptime - $0 < 600 } ?? false }
    /// Most pages close their connections once they are loaded.
    private var siteOpenedAt: TimeInterval?
    private lazy var ports = RemoteHostPorts { [weak self] stream, message in self?.send(.port(stream: stream, message)) }

    /// The terminals and the screen it has open here.
    private lazy var bytes: RemoteBytesDesk = {
        let desk = RemoteBytesDesk { [weak self] stream, message in self?.send(.stream(stream, message)) }
        desk.mayUse = { [weak self] kind in self?.may(kind) ?? false }
        desk.onOpen = { [weak self] end, what in
            guard let self, let device else { return .refused }
            return open(end, what, for: device)
        }
        return desk
    }()
    private func may(_ kind: RemoteBytesKind) -> Bool {
        guard let device else { return false }
        return kind == .ssh ? !isPhone && RemoteHostWork.shared.mayWork(device) : RemoteHostGrants.shared.grants(of: device).allows(kind)
    }
    /// Those the person at the other end uses, not an agent there.
    var ownStreams: Int { bytes.count - bytes.count(of: .ssh) }
    /// How many of them.
    var streams: Int { bytes.count }
    private var saidGrants: RemoteGrantState?
    private var saidTerminals: [RemoteTerminal]?

    init(host: RemoteHost, line: RemoteDirectLine? = nil, send: @escaping (Data) -> Void, close: @escaping () -> Void) {
        self.host = host
        self.line = line
        isDirect = line != nil
        let binding = line?.binding
        sendLine = send
        self.close = close
        Task { @MainActor [weak self] in
            let identity = await RemoteMac.identity()
            guard let self, !self.isEnded else { return }
            guard let identity else { return self.refuse(.tryLater) }
            self.identity = identity
            self.handshake = RemoteHostHandshake(identity: identity, name: RemoteMac.name, binding: binding,
                                                  allowsOwnKey: RemoteMachines.playsBoth || binding == nil && self.host?.isVouched(identity.id, by: identity) == true)
            let lines = self.early
            self.early = []
            lines.forEach(self.receive)
        }
        // One that never finishes the handshake doesn't hold a place on the socket.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.device == nil, !self.isWaiting else { return }
                self.refuse(.wrongProof)
            }
        }
    }

    // MARK: In

    func receive(_ line: Data) {
        guard !isEnded else { return }
        lastHeard = Date()
        if device != nil {
            if let request = RemoteWire.read(RemoteRequest.self, from: line) { take(request) }
            return
        }
        guard handshake != nil else {
            if early.count < 4 { early.append(line) }
            return
        }
        guard !isWaiting, let greeting = RemoteWire.read(RemoteGreeting.self, from: line) else { return }
        // Before this Mac says its name: nobody it doesn't know gets that far while its page isn't open.
        if isDirect, case .hello(_, _, let id, _, _, let kind) = greeting, let host {
            guard host.mayAsk(id, as: RemoteDeviceKind(said: kind), on: self) else { return refuse(.notLooking) }
        }
        guard let step = handshake?.receive(greeting) else { return }
        // Before the answer goes out. One that is refused anyway doesn't count.
        if case .hello(_, _, let id, _, _, let kind) = greeting, case .send = step, let host,
           !host.mayTry(id, as: RemoteDeviceKind(said: kind), on: self) { return refuse(.tryLater) }
        switch step {
        case .send(let greeting): sendLine(RemoteWire.line(greeting))
        case .refuse(let why): refuse(why)
        case .proved(let device, let name, let kind, let code): host?.proved(self, device: device, name: name, kind: kind, code: code)
        }
    }

    func take(_ request: RemoteRequest) {
        // Done now, its answer could get lost with this Aere, and the next one would do it again.
        if RemoteHostUpdates.shared.holds(request, from: self) { return }
        switch request {
        case .ping: send(.pong)
        case .mutual(let about):
            guard isDirect, !isPhone, let device else { return }
            host?.isMutual(device, about: about)
        case .forgetMe:
            // One that is connected directly may have come over SSH this time.
            guard let device, let host, isDirect || host.devices.contains(where: { $0.id == device && $0.isDirect == true }) else { return }
            if host.unconfirmed?.connection === self { host.leaves(self, isSaid: true) } else { host.remove(device) }
        case .askAgain:
            guard isDirect, let device else { return }
            host?.askAgain(device, on: self)
        case .folders(let id, let path):
            guard id.count <= 100 else { return }
            Task { @MainActor [weak self] in
                let folders = await RemoteHostProjects.folders(path)
                self?.send(.folders(id: id, folders))
            }
        case .projectSettings(let id, let project):
            guard isPhone, id.count <= 100 else { return }
            followAgents()
            Task { @MainActor [weak self] in
                let settings = await RemoteHostProjectSettings.look(at: project)
                self?.setup = settings.map { (project, $0) }
                self?.send(.projectSettings(id: id, settings))
                if let settings { self?.sayPictures(of: settings) }
            }
        case .media(let id, let key, let ask):
            guard isPhone, id.count <= 100 else { return }
            guard watched.contains(key), lookings < Self.maxLookings else { return send(.media(id: id, RemoteMedia(.offline))) }
            lookings += 1
            Task { @MainActor [weak self] in
                let media = await RemoteHostMedia.shared.answer(ask, in: key)
                self?.lookings -= 1
                self?.send(.media(id: id, media))
            }
        case .artifact(let id, let key, let ask):
            guard isPhone, id.count <= 100 else { return }
            guard watched.contains(key) || RemoteHostArtifacts.isList(key), lookings < Self.maxLookings else { return send(.artifact(id: id, RemoteArtifact(.later))) }
            lookings += 1
            Task { @MainActor [weak self] in
                let artifact = await RemoteHostArtifacts.answer(ask, in: key) {
                    // It hears of changes to those that the chat names.
                    if let self, watched.contains(key) { artifacts[key, default: []].insert(ask.artifact) }
                }
                guard let self else { return }
                lookings -= 1
                send(.artifact(id: id, artifact))
            }
        case .file(let id, let part):
            guard isPhone, id.count <= 100, let device, host?.isStillAllowed(device) == true else { return }
            send(.file(id: id, RemoteHostFiles.shared.take(part, from: device)))
        case .usage:
            guard isPhone else { return }
            askedForUsage = Date()
            Task { await RemoteHostUsage.askAgents() }
        case .notes(let follows):
            guard isPhone else { return }
            followsNotes = follows
            saidNotes = nil
            sayNotes()
        case .settings(let follows):
            guard isPhone else { return }
            followsSettings = follows
            saidSettings = nil
            saySettings()
            if follows { Task { await RemoteHostKeys.look() } }
        case .changeKey(let id, let change):
            guard isPhone, id.count <= 100, let device, let host, host.isStillAllowed(device) else { return }
            guard lookings < Self.maxLookings else { return send(.keyChanged(id: id, RemoteKeyAnswer(problem: "That Mac is busy. Try again in a moment."))) }
            lookings += 1
            Task { @MainActor [weak self] in
                let answer = await RemoteHostKeys.change(change)
                self?.lookings -= 1
                self?.send(.keyChanged(id: id, answer))
            }
        case .note(let id, let owner, let file):
            guard isPhone, id.count <= 100 else { return }
            send(.note(id: id, text: RemoteHostNotes.text(of: file, owner: owner)))
        case .plugins(let agent):
            guard isPhone else { return }
            followedPlugins = agent.flatMap(RemoteHostPlugins.kind)
            saidPlugins = nil
            guard let followedPlugins else { return }
            followAgents()
            RemoteHostPlugins.read(followedPlugins) { [weak self] in self?.sayPlugins() }
            sayPlugins()
        case .watch(let key, let have, let most):
            guard watched.contains(key) || watched.count < Self.maxWatched else { return }
            // Also when it is watched already: the device missed something and wants all of it.
            watched.remove(key)
            ends[key] = most
            host?.watch(key, from: have, on: self)
        case .unwatch(let key):
            watched.remove(key)
            artifacts[key] = nil
            ends[key] = nil
            saidOptions[key.uuidString] = nil
            saidCommands[key.uuidString] = nil
            saidUsage[key.uuidString] = nil
            host?.followStreams()
        case .seen(let key):
            guard watched.contains(key) else { return }
            RemoteHostActions.seen(key)
        case .port(let stream, let message):
            // A phone has no use for them (`projects` doesn't offer it).
            guard !isPhone, let device, let host, host.isStillAllowed(device) else { return }
            if case .open = message { siteOpenedAt = ProcessInfo.processInfo.systemUptime }
            ports.hear(message, on: stream)
        case .stream(let stream, let message): bytes.hearOpener(message, on: stream)
        case .askGrant(let id, let ask):
            // Nor behind a message: the person waits for the question.
            guard id.count <= 100, let device, let host else { return }
            if let done = host.presses[device]?.answer(to: id) { return send(.done(id: id, problem: done)) }
            let problem = RemoteHostGrants.shared.ask(ask, from: device)
            host.presses[device, default: RemotePresses()].note(id, problem: problem)
            send(.done(id: id, problem: problem))
        case .offersBrowser(let offers):
            // The app on a phone has no browser for the agents here.
            guard !isPhone else { return }
            offersBrowser = offers
            if offers { RemoteHostBrowsers.shared.sayOpen(to: self) } else { RemoteHostBrowsers.shared.ended(self) }
        case .browseWaits, .browsed:
            guard !isPhone, let device else { return }
            RemoteHostBrowsers.shared.hear(request, from: device)
        case .signIn(let id, _, _):
            // Nor behind that one; in the order they came, for nothing here waits for the agent.
            guard isPhone, id.count <= 100, let device, let host, host.isStillAllowed(device) else { return }
            host.lastPressAt = ProcessInfo.processInfo.systemUptime
            if let done = host.presses[device]?.answer(to: id) { return send(.done(id: id, problem: done)) }
            Task { @MainActor [weak self] in
                let problem = await RemoteHostActions.perform(request, device: device, isPhone: true)
                host.presses[device, default: RemotePresses()].note(id, problem: problem)
                self?.send(.done(id: id, problem: problem))
            }
        case .stop, .stopWork:
            // Not behind a message that is still waking an agent.
            guard let id = request.pressID, id.count <= 100, let device, let host else { return }
            host.lastPressAt = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                // Sent again after a broken line: by now it could stop the next turn.
                if let done = host.presses[device]?.answer(to: id) { self?.send(.done(id: id, problem: done)); return }
                let problem = await RemoteHostActions.perform(request, device: device)
                host.presses[device, default: RemotePresses()].note(id, problem: problem)
                self?.send(.done(id: id, problem: problem))
            }
        case .update(let id, _):
            // Nor behind that one, or it would wait for the very agent it is asked to stop.
            guard isPhone, id.count <= 100, let device, let host, host.isStillAllowed(device) else { return }
            if let done = host.presses[device]?.answer(to: id) { return send(.done(id: id, problem: done)) }
            Task { @MainActor [weak self] in
                let problem = await RemoteHostActions.perform(request, device: device, isPhone: true)
                host.presses[device, default: RemotePresses()].note(id, problem: problem)
                self?.send(.done(id: id, problem: problem))
            }
        case .option(let id, let key, _, _, _):
            guard let device, let host else { return }
            // After what came before it: the chat may only be about to start.
            carryOut(request, id, after: [host.work[device], host.picks[key]]) { host.picks[key] = $0 }
        case .changePlugin(let id, let agent, _, _):
            // In the order they came for that agent, and nothing else waits for them.
            guard isPhone, let host, RemoteHostPlugins.kind(agent) != nil else { return }
            carryOut(request, id, after: [host.plugins[agent]]) { host.plugins[agent] = $0 }
        case .send, .answer, .approve, .card, .move, .register, .project, .newChat, .chatFolder, .edit, .queue, .alerts, .tryAlert, .changeNote, .changeSetting, .artifactEdit:
            guard let id = request.pressID, let device, let host else { return }
            let pick: Task<Void, Never>? = if case .send(_, _, let chat?, _, _, _, _) = request { host.picks[chat] } else { nil }
            carryOut(request, id, after: [host.work[device], pick]) { host.work[device] = $0 }
        }
    }

    /// Does it once all of `earlier` is done, and once however often it is sent. `keep`: those that come later wait for it there.
    private func carryOut(_ request: RemoteRequest, _ id: String, after earlier: [Task<Void, Never>?], keep: (Task<Void, Never>) -> Void) {
        guard id.count <= 100, let device, let host else { return }
        // Outer nil: not done yet.
        if let done = host.presses[device]?.answer(to: id) { return send(.done(id: id, problem: done)) }
        let isPhone = isPhone
        host.lastPressAt = ProcessInfo.processInfo.systemUptime
        keep(Task { @MainActor [weak self] in
            for one in earlier { await one?.value }
            // As what it was when it asked.
            guard host.isStillAllowed(device), host.isPhone(device) == isPhone else {
                self?.send(.done(id: id, problem: RemoteHost.isNotLetIn))
                return
            }
            // Sent twice while the first was still on its way.
            if let done = host.presses[device]?.answer(to: id) { self?.send(.done(id: id, problem: done)); return }
            let problem = await RemoteHostActions.perform(request, device: device, isPhone: isPhone)
            host.presses[device, default: RemotePresses()].note(id, problem: problem)
            // The connection may have been made again meanwhile.
            for connection in host.connections where connection.device == device { connection.send(.done(id: id, problem: problem)) }
        })
    }

    // MARK: Out

    func wait(_ code: String) {
        isWaiting = true
        sendLine(RemoteWire.line(RemoteGreeting.waiting(code: code)))
    }

    func welcome(_ device: String, isPhone: Bool) {
        guard !isEnded else { return }
        isWaiting = false
        self.device = device
        self.isPhone = isPhone
        if let line { RemoteDirectCenter.shared.isKnown(line, as: device) }
        sendLine(RemoteWire.line(RemoteGreeting.welcome(app: RemoteMac.appVersion)))
        show(RemoteHostChats.projects())
        RemoteHostGrants.shared.isBack(device)
        followGrants()
        if isPhone {
            offerAlerts()
            sayWhereThisMacIs()
            RemoteHostSignIns.shared.sayAgain(to: self)
            RemoteHostSignIns.shared.look()
        }
        Task {
            await RemoteHostProjects.lookForAgents()
            await RemoteHostOptions.askAgents()
        }
        host?.followPullStates()
    }

    /// A phone was given this Mac's addresses with its setup link. Tailscale may have come on since, or the network is another.
    private func sayWhereThisMacIs() {
        Task { @MainActor [weak self] in
            let now = await RemoteSetupHost.addressesNow()
            guard let self, !self.isEnded, !now.isEmpty else { return }
            self.addresses = now
            self.show(RemoteHostChats.projects())
        }
    }

    // MARK: The terminal and the screen

    private func open(_ end: RemoteBytesEnd, _ what: String, for device: String) -> RemoteBytesProblem? {
        switch end.kind {
        case .terminal:
            guard let opening = RemoteWire.read(RemoteTerminalOpening.self, from: Data(what.utf8)) else { return .refused }
            if let problem = MacTerminals.shared.open(opening, on: end, for: device) { return problem }
<<<<<<< HEAD
        case .screen:
            guard let opening = RemoteWire.read(RemoteScreenOpening.self, from: Data(what.utf8)), let name = host?.devices.first(where: { $0.id == device })?.name else { return .refused }
            if let problem = MacScreen.shared.open(opening, on: end, for: device, name: name) { return problem }
=======
        case .screen: return .refused
        case .ssh:
            guard let opening = RemoteWire.read(RemoteWorkOpening.self, from: Data(what.utf8)) else { return .refused }
            return RemoteHostWork.shared.open(opening, on: end, for: device)
>>>>>>> origin/main
        }
        // After this message is done with: it writes the list of devices.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.host?.isUsed(by: device) } }
        return nil
    }

    /// What it may was changed, or the question about it: it is told, and what it may not any more is over.
    func followGrants() {
        guard let device, !isEnded else { return }
        let now = RemoteHostGrants.shared.state(for: device)
        for kind in RemoteBytesKind.allCases where !may(kind) { bytes.endAll(kind, .notAllowed) }
        // The list first: a device that may from now on knows which ones there are, and doesn't start one more.
        sayTerminals()
        guard now != saidGrants else { return }
        saidGrants = now
        send(.grants(now))
    }

    func sayTerminals() {
        guard let device, !isEnded else { return }
        let may = RemoteHostGrants.shared.grants(of: device).terminal, now = may ? MacTerminals.shared.list : []
        // (It may still have the list from before the line was gone.)
        guard may || saidTerminals != nil, now != saidTerminals else { return }
        saidTerminals = now
        send(.terminals(now))
    }

    /// Whether this phone gets alerts, and what it opens them with.
    func offerAlerts() {
        guard isPhone, let device else { return }
        send(.alerts(RemoteHostAlerts.shared.offer(to: device, from: identity)))
    }

    func refuse(_ why: RemoteRefusal) {
        guard !isEnded else { return }
        sendLine(RemoteWire.line(RemoteGreeting.refused(why)))
        isEnded = true
        close()
    }

    func end(_ why: RemoteEnding) {
        guard !isEnded else { return }
        guard device != nil else { return refuse(why == .sharingOff ? .sharingOff : .notOpen) }
        send(.ended(why))
        isEnded = true
        streamsEnded()
        ports.endAll()
        offersBrowser = false
        RemoteHostBrowsers.shared.ended(self)
        close()
    }

    /// The socket is gone.
    func closed() {
        isEnded = true
        streamsEnded()
        ports.endAll()
        offersBrowser = false
        RemoteHostBrowsers.shared.ended(self)
        host?.closed(self)
    }

    /// The terminals go on; it takes them up again when it is back.
    private func streamsEnded() {
        guard let device, streams > 0 else { return }
        let isInUse = ownStreams > 0
        bytes.lineEnded()
        guard isInUse else { return }
        DispatchQueue.main.async { [weak host] in MainActor.assumeIsolated { host?.isUsed(by: device) } }
    }

    func send(_ event: RemoteEvent) {
        guard !isEnded, device != nil else { return }
        number += 1
        sendLine(RemoteWire.line(RemoteNumbered(n: number, event: event)))
    }

    func watches(_ key: UUID) -> Bool { watched.contains(key) }
    /// Nil: any of them.
    func artifactChanged(_ id: UUID?) {
        for one in Set(artifacts.values.joined()) where id == nil || one == id { send(.artifactChanged(one)) }
        sayArtifacts()
    }

    private func sayArtifacts() {
        guard isPhone, let now = RemoteHostArtifacts.lists() else { return }
        for (project, items) in now where saidArtifacts[project] != items { send(.artifacts(project: project, items)) }
        saidArtifacts = now
    }

    func startWatching(_ key: UUID) {
        watched.insert(key)
        sayOptions(of: key)
        sayUsage(of: key)
        sayLimits()
    }
    /// All of a chat, or its end where the device asked for that.
    func send(chat: RemoteChat) {
        var chat = ends[chat.id].map { chat.ending($0) } ?? chat
        if isPhone { chat.sizes = RemoteHostMedia.shared.sizes(in: chat) }
        send(.chat(chat))
    }

    /// What can be picked for a chat it looks at.
    func sayOptions(of key: UUID) {
        guard isPhone else { return }
        // Asleep: nothing until it is awake.
        guard case .live(let chat) = RemoteHostChats.find(key) else { return say([], of: "", in: key) }
        say(chat.shownOptions, of: chat.choice.kind.rawValue, in: key)
        say(RemoteHostCommands.Source(kind: chat.choice.kind, sent: chat.commands, found: chat.watchedSkills), in: key)
    }

    /// And for the next chat with each agent that is ready here.
    func sayOptionsOfNewChats() {
        guard isPhone, device != nil else { return }
        for agent in RemoteHostProjects.agents ?? [] {
            guard let kind = AgentPaneAgentKind(rawValue: agent.kind) else { continue }
            say(AgentPaneOptionsMemory.predicted(for: kind, mustAsk: true), of: agent.kind, in: nil, isComing: RemoteHostOptions.asking.contains(kind))
            say(RemoteHostCommands.Source(kind: kind, sent: AgentPaneCommandsMemory.last(for: kind)), in: nil)
        }
    }

    private func say(_ commands: RemoteHostCommands.Source, in chat: UUID?) {
        let key = chat?.uuidString ?? commands.kind.rawValue
        guard commands != saidCommands[key] else { return }
        saidCommands[key] = commands
        send(.commands(RemoteAgentCommands(agent: commands.kind.rawValue, chat: chat, commands: commands.wire)))
    }

    private func say(_ options: [AgentChatConfigOption], of agent: String, in chat: UUID?, isComing: Bool = false) {
        let key = chat?.uuidString ?? agent
        // The first time also that there is none: the phone may have a list from before.
        let kind = AgentPaneAgentKind(rawValue: agent), usual = chat == nil ? kind.flatMap { kind in AgentPanePermissionDefault.option(in: options).flatMap { RemoteHostOptions.usualOnlyHere(of: kind, in: $0) } } : nil
        guard options != saidOptions[key] || isComing != saidComing.contains(key) || usual != saidUsual[key] else { return }
        (saidOptions[key], saidUsual[key]) = (options, usual)
        if isComing { saidComing.insert(key) } else { saidComing.remove(key) }
        send(.options(RemoteOptions(agent: agent, chat: chat, options: kind.map { RemoteHostOptions.wire(options, of: $0, usual: chat == nil) } ?? [], isComing: isComing ? true : nil)))
    }

    /// How full a chat is that it looks at, and its tokens.
    func sayUsage(of key: UUID) {
        guard isPhone, case .live(let chat) = RemoteHostChats.find(key) else { return }
        let agent = chat.choice.kind.rawValue
        var usage = AgentInkwell.report(chat.usage, of: agent, chat: key)
        usage.full = chat.usage.contextFraction.map(RemoteUsageText.inSteps)
        if usage != RemoteUsage(agent: agent, chat: key) || saidUsage[key.uuidString] != nil { say(usage) }
    }

    /// The limits of every agent that is ready here, and of those whose chats it looks at: one that was signed out meanwhile isn't ready.
    func sayLimits() {
        guard isPhone else { return }
        let chats = watched.compactMap { key in if case .live(let chat) = RemoteHostChats.find(key) { chat.choice.kind.rawValue } else { nil } }
        for agent in Set((RemoteHostProjects.agents ?? []).map(\.kind) + chats) {
            if let usage = AgentPaneAgentKind(rawValue: agent).flatMap(RemoteHostUsage.limits) ?? (askedForUsage == nil ? nil : RemoteUsage(agent: agent)) { say(usage) }
        }
    }

    private func say(_ usage: RemoteUsage) {
        let key = usage.chat?.uuidString ?? usage.agent
        guard saidUsage[key] != usage else { return }
        saidUsage[key] = usage
        send(.usage(usage))
    }

    /// Which Aere this is, and whether a newer one can go in.
    func say(_ update: RemoteUpdate?) {
        guard isPhone, device != nil, let update, update != saidUpdate else { return }
        saidUpdate = update
        send(.update(update))
    }

    func saySettings() {
        guard followsSettings, device != nil else { return }
        let now = RemoteHostSettings.now()
        guard now != saidSettings else { return }
        saidSettings = now
        send(.settings(now))
    }

    func sayNotes() {
        guard followsNotes, device != nil else { return }
        let now = RemoteHostNotes.all()
        guard now != saidNotes else { return }
        saidNotes = now
        send(.notes(now))
    }

    /// What the agents or their marketplaces say anew.
    private func followAgents() {
        let changed: () -> Void = { [weak self] in
            self?.sayPlugins()
            self?.saySetup()
        }
        AgentPluginsBoard.shared.watch(self, changed)
        ProjectMarketplace.shared.watch(self, changed)
    }

    private func sayPlugins() {
        guard let followedPlugins, device != nil else { return }
        let now = RemoteHostPlugins.look(at: followedPlugins)
        guard now != saidPlugins else { return }
        saidPlugins = now
        send(.plugins(now))
        sayKitPictures(now.items.map(\.picture))
    }

    /// Each once, as soon as it is here.
    func sayKitPictures(_ new: [RemoteKitPicture] = []) {
        guard isPhone, device != nil else { return }
        awaitedPictures.formUnion(new.compactMap(\.key))
        awaitedPictures.subtract(saidPictures)
        for key in awaitedPictures.sorted() {
            guard let event = RemoteHostPlugins.event(for: key) else { continue }
            saidPictures.insert(key)
            awaitedPictures.remove(key)
            send(event)
        }
    }

    private func sayPictures(of settings: RemoteProjectSettings) { sayKitPictures((settings.parts ?? []).compactMap(\.picture) + (settings.agentItems ?? []).map(\.picture)) }

    /// The phone shows it, until it asks about another one or none (`RemoteWire.noProject`).
    private func saySetup() {
        guard let setup, device != nil, RemoteHostChats.isOpen(setup.project), let project = AereProjects.project(setup.project) else { return }
        let now = RemoteHostProjectSettings.settings(of: project)
        guard now != setup.said else { return }
        self.setup?.said = now
        send(.projectSetup(project: setup.project, now))
        sayPictures(of: now)
    }

    func show(_ projects: RemoteProjects) {
        defer { sayOptionsOfNewChats(); sayLimits(); sayNotes(); saySettings(); sayArtifacts(); saySetup(); if isPhone { say(RemoteHostUpdates.shared.now()) } }
        var projects = projects
        // (Another Mac has no page for them.)
        if !isPhone { projects.archived = nil }
        guard projects != lastProjects || addresses != nil else { return }
        let hadChats = lastProjects?.chats, hadArchived = lastProjects?.archived, had = lastProjects?.projects.reduce(into: [UUID: String?]()) { $0[$1.id] = $1.icon } ?? [:]
        lastProjects = projects
        guard isPhone else { return send(.projects(projects)) }
        // The list goes out with every change of a thread: a phone on the road gets each picture once.
        var light = projects
        light.opensPorts = nil
        light.addresses = addresses
        addresses = nil
        light.leaveOutChats(known: hadChats)
        // One that comes directly has to find this Mac again, also from elsewhere.
        if !isDirect { light.about = nil }
        for index in light.projects.indices where had[light.projects[index].id] == .some(light.projects[index].icon) { light.projects[index].icon = nil }
        if light.archived == hadArchived { light.archived = nil }
        send(.projects(light))
    }
}

extension RemoteHost {
    func isStillAllowed(_ device: String) -> Bool { (isSharing || unconfirmed?.device == device) && devices.contains { $0.id == device } }
}
