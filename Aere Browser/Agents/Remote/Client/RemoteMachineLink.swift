//
//  RemoteMachineLink.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Mac adapter over the shared `RemoteLinkCore` primitives: owns SSH/direct
//  transport, multi-address fallback, Mac host capability tracking, and NotificationCenter fan-out.
//

import AereAgentKit
import AppKit
import Foundation
import Network

@MainActor
final class RemoteMachineLink {
    typealias State = RemoteLinkState

    let id: UUID
    private(set) var machine: RemoteMachine
    private(set) var state: State = .off {
        didSet {
            guard state != oldValue else { return }
            onChange?()
            RemoteMachines.shared.changed()
        }
    }
    /// What is said now is heard there. (The line goes a moment before `state` says so.)
    var hasLine: Bool { state == .on && pipe != nil }
    /// How far the connection is, for the guide's checklist: SSH let it in, and Aere there answered.
    private(set) var hasAnswered = false
    /// The projects as that Mac last said. Nil: not since Aere started here.
    private(set) var projects: [RemoteProject]?
    /// Wire capabilities advertised by the host in its latest `RemoteProjects`.
    private(set) var capabilities: RemoteCapabilities = []
    var opensPorts: Bool { capabilities.contains(.opensPorts) }
    var looksForAgents: Bool { capabilities.contains(.looksForAgents) }
    /// Model, mode and thinking options keyed by `chat.uuidString` (or `agent` kind for new chats).
    private(set) var options: [String: RemoteOptions] = [:]
    /// `/` commands and skills keyed by `chat.uuidString` (or `agent` kind for new chats).
    private(set) var commands: [String: RemoteAgentCommands] = [:]
    /// Context usage (by `chat.uuidString`) and plan limits (by `agent` kind).
    private(set) var usage: [String: RemoteUsage] = [:]
    /// Memory notes from the host while subscribed (`followNotes`).
    private(set) var notes: RemoteNotes?
    /// Artifacts listed by the host, keyed by project UUID (or `RemoteWire.noProject`).
    private(set) var artifacts: [UUID: [RemoteArtifactItem]] = [:]
    /// Latest known settings for each project.
    private(set) var projectSettings: [UUID: RemoteProjectSettings] = [:]
    /// Small PNG icons sent by the host for plugins/tools.
    private(set) var kitPictures: [String: (image: NSImage, isWhole: Bool)] = [:]
    private var followsNotesCount = 0
    /// (Linux host) Projects there are made from here, with one of these agents. Nil: a Mac.
    private(set) var agents: [RemoteAgent]?
    /// Its chats outside projects, the newest first. Nil: an Aere from before that.
    private(set) var chatList: [RemoteThread]?
    /// The version of Aere's program there. Nil: a Mac.
    private(set) var linuxProgram: String?
    /// What that Mac's person allowed this one besides its projects. Nil: an Aere from before that, or not connected since Aere started here.
    private(set) var grants: RemoteGrantState?
    /// Its terminals, the oldest first.
    private(set) var terminals: [RemoteTerminal] = []
    /// Those that are open here, and its screen.
    private(set) lazy var bytes = RemoteBytesDesk { [weak self] stream, message in self?.ask(.stream(stream, message)) }
    /// When what is on screen was last true. Nil while it is connected.
    private(set) var staleSince: Date?
    var chats: [UUID: RemoteChat] { session.chats }
    var gone: Set<UUID> { session.gone }

    var onChange: (() -> Void)?
    static let chatDidChange = Notification.Name("aere.remoteMachineLink.chatDidChange")
    static let optionsDidChange = Notification.Name("aere.remoteMachineLink.optionsDidChange")
    static let usageDidChange = Notification.Name("aere.remoteMachineLink.usageDidChange")
    static let notesDidChange = Notification.Name("aere.remoteMachineLink.notesDidChange")
    static let artifactsDidChange = Notification.Name("aere.remoteMachineLink.artifactsDidChange")
    static let settingsDidChange = Notification.Name("aere.remoteMachineLink.settingsDidChange")
    static let mediaDidChange = Notification.Name("aere.remoteMachineLink.mediaDidChange")

    private var session = RemoteWireSession()
    private let pressQueue = RemotePressQueue()
    private let folderAsks = RemoteAskTable<Result<RemoteFolders, RemoteTrouble>>()
    private let settingsAsks = RemoteAskTable<RemoteProjectSettings?>()
    private let noteAsks = RemoteAskTable<String?>()
    private let artifactAsks = RemoteAskTable<RemoteArtifact>()
    private let mediaAsks = RemoteAskTable<RemoteMedia>()
    private let fileAsks = RemoteAskTable<RemoteFileState>()
    private var settingsProjects: [String: UUID] = [:]

    private var pipe: (any RemotePipe)?
    private var handshake: RemoteDeviceHandshake?
    private var attempt = 0
    private var generation = 0
    private var retry: DispatchWorkItem?
    private var stall: DispatchWorkItem?
    private var addresses: [String] = []
    private var firstTrouble: RemoteTrouble?
    private var isElsewhere = false
    private var keyFiles: (key: String, knownHosts: String)?
    private(set) var identity: RemoteIdentity?
    private var checks: [(Bool) -> Void] = []
    private var checkNumber = 0
    private var lastHeard = Date.distantPast
    /// The key from a setup link, until this Mac's own is registered (the guide).
    var setupKey: RemoteSSHKey?
    /// It is being connected (`RemotePairing`): what is known of it before its key is. Nil once it is in the list.
    struct Pairing {
        var sign: String?
        var place: NWEndpoint?
    }
    var pairing: Pairing?
    private var whenForgotten: (() -> Void)?

    static let unsureProblem = RemotePressQueue.unsureProblem

    init(machine: RemoteMachine) {
        id = machine.id
        self.machine = machine
    }

    func noteLinux() { machine.isLinux = true }
    var isOn: Bool { state.isOn }
    var name: String { RemoteMachines.shared.machine(id)?.name ?? machine.name }
    var shownProjects: [RemoteProject] {
        projects ?? (RemoteMachines.shared.machine(id)?.projects ?? []).map { RemoteProject(id: $0.id, name: $0.name, icon: $0.icon) }
    }
    func project(_ id: UUID) -> RemoteProject? { shownProjects.first { $0.id == id } }

    #if DEBUG
    var testFollowsNotesCount: Int { followsNotesCount }
    var testSettingsFetcher: ((UUID, @escaping (RemoteProjectSettings?) -> Void) -> Void)?
    var testPressHandler: ((RemoteRequest, @escaping (String?) -> Void) -> Void)?
    func setStateForTesting(isOn: Bool, macSharesAll: Bool? = nil) {
        if let macSharesAll { capabilities.set(.macSharesAll, macSharesAll) }
        state = isOn ? .on : .off
    }
    func seedProjectSettingsForTesting(project: UUID, name: String = "Aere", settings: RemoteProjectSettings,
                                       isMuted: Bool? = nil, tokenTotals: RemoteUsage.TokenTotals? = nil,
                                       isOn: Bool = false, macSharesAll: Bool = true, notes: RemoteNotes? = nil) {
        capabilities.set(.macSharesAll, macSharesAll)
        projects = [RemoteProject(id: project, name: name, isMuted: isMuted, tokenTotals: tokenTotals)]
        projectSettings[project] = settings
        if let notes { self.notes = notes }
        state = isOn ? .on : .off
    }
    #endif

    // MARK: Connecting

    func connect() {
        guard pipe == nil else { return }
        retry?.cancel()
        retry = nil
        machine = RemoteMachines.shared.machine(id) ?? machine
        firstTrouble = nil
        isElsewhere = false
        addresses = []
        hasAnswered = false
        generation += 1
        state = .connecting(isAgain: projects != nil)
        let current = generation
        Task { @MainActor [weak self] in
            guard let identity = await RemoteMac.identity() else {
                self?.fail(.other("Aere couldn\u{2019}t read your keychain. Unlock it and try again."), generation: current)
                return
            }
            guard let self, self.generation == current else { return }
            self.identity = identity
            if self.machine.ownKey != nil, RemoteMachines.pipeOverride == nil { await self.startWithOwnKey(current) } else { self.start(current) }
        }
    }

    private func start(_ current: Int) {
        if let make = RemoteMachines.pipeOverride { return run(make(machine), current) }
        if let route = machine.direct { return run(RemoteDirectPipe(route: route, host: machine.host, sign: pairing?.sign, place: pairing?.place), current) }
        guard let target = machine.address.flatMap({ RemoteTarget($0) }), let arguments = RemoteSSH.arguments(for: target, helperPath: machine.helperPath) else {
            return fail(.unknownName, generation: current)
        }
        run(RemoteSSHPipe(arguments: arguments), current)
    }

    private func startWithOwnKey(_ current: Int) async {
        guard let route = machine.ownKey else { return }
        var key = setupKey
        if key == nil {
            switch await RemoteMac.keys.secret(RemoteKeyName.ssh(id)) {
            case .success(let secret): key = secret.flatMap { RemoteSSHKey(secret: $0) }
            case .failure: return fail(.other("Aere couldn\u{2019}t read your keychain. Unlock it and try again."), generation: current)
            }
        }
        guard let key else { return fail(.keyRefused, generation: current) }
        let answering = await RemoteKnock.answering(route.addresses)
        guard generation == current else { return }
        guard let files = RemoteOwnKeyFiles.write(key, route: route, machine: id) else {
            return fail(.other("Aere couldn\u{2019}t write the key for this Mac to disk."), generation: current)
        }
        keyFiles = files
        addresses = answering.isEmpty ? Array(route.addresses.prefix(1)) : answering
        tryNextAddress(current)
    }

    private func tryNextAddress(_ current: Int) {
        guard !addresses.isEmpty, let route = machine.ownKey, let keyFiles else { return fail(firstTrouble ?? .unreachable, generation: current) }
        guard let arguments = route.arguments(address: addresses.removeFirst(), keyFile: keyFiles.key, knownHostsFile: keyFiles.knownHosts) else {
            return tryNextAddress(current)
        }
        run(RemoteSSHPipe(arguments: arguments), current)
    }

    private func run(_ pipe: any RemotePipe, _ current: Int) {
        guard let identity else { return }
        self.pipe = pipe
        session.resetSequence()
        func greet(_ binding: String?) {
            let wasConnected = binding == nil && RemoteMachines.shared.list.contains { $0.host == identity.id }
            let handshake = RemoteDeviceHandshake(identity: identity, name: RemoteMac.name, knownHost: machine.host, binding: binding,
                                                  allowsOwnKey: RemoteMachines.playsBoth || wasConnected)
            self.handshake = handshake
            if pairing != nil { (pipe as? RemoteDirectPipe)?.line?.say(.connects) }
            pipe.send(RemoteWire.line(handshake.hello))
        }
        pipe.onLine = { [weak self] line in self?.receive(line, current) }
        pipe.onErrorText = { [weak self] text in
            guard let self, self.generation == current, self.handshakeIsOpen, let url = RemoteTrouble.tailscaleCheck(in: text) else { return }
            self.state = .trouble(.tailscaleCheck(url))
        }
        pipe.onEnd = { [weak self] code, text in self?.ended(code, text, current) }
        if let direct = pipe as? RemoteDirectPipe {
            direct.onOpen = { [weak self] binding in
                guard let self, self.generation == current else { return }
                self.watchForSilence(current, seconds: 40)
                greet(binding)
            }
            direct.onTrouble = { [weak self] why in
                guard let self, self.generation == current else { return }
                guard !self.isOn, self.pairing == nil, [.unreachable, .nothingAnswers].contains(why),
                      let target = self.machine.address.flatMap({ RemoteTarget($0) }),
                      let arguments = RemoteSSH.arguments(for: target, helperPath: self.machine.helperPath) else { return self.stop(self.isOn ? .lost : why) }
                self.firstTrouble = why
                self.pipe = nil
                self.run(RemoteSSHPipe(arguments: arguments), current)
            }
            watchForSilence(current, seconds: pairing == nil ? 40 : RemoteDialer.patience + 20)
            return direct.start()
        }
        pipe.start()
        greet(nil)
        watchForSilence(current, seconds: 40)
    }

    private var handshakeIsOpen: Bool {
        switch state {
        case .connecting, .trouble(.tailscaleCheck): true
        case .off, .waiting, .on, .trouble: false
        }
    }

    private func receive(_ line: Data, _ current: Int) {
        guard generation == current else { return }
        if isOn { return take(line) }
        guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line), let step = handshake?.receive(greeting) else { return }
        hasAnswered = true
        RemoteOwnKeyFiles.remove(id)
        switch step {
        case .send(let greeting):
            pipe?.send(RemoteWire.line(greeting))
            onChange?()
        case .showCode(let code):
            stall?.cancel()
            state = .waiting(code: code)
        case .refused(let why): stop(.init(why))
        case .otherHost(let name): stop(.otherMachine(name: name))
        case .welcome(let host, let hostName, _):
            attempt = 0
            staleSince = nil
            firstTrouble = nil
            isElsewhere = false
            addresses = []
            machine.host = host
            if machine.isRenamed != true { machine.name = hostName }
            RemoteMachines.shared.update(id) { $0.host = host; if $0.isRenamed != true { $0.name = hostName }; $0.lastSeen = Date() }
            if let line = (pipe as? RemoteDirectPipe)?.line { RemoteDirectCenter.shared.isKnown(line, as: host) }
            state = .on
            guard generation == current, isOn else { return }
            if pairing == nil { saysItIsMutual() }
            for key in session.watching.keys { pipe?.send(RemoteWire.line(RemoteRequest.watch(chat: key, have: session.chats[key]?.mark))) }
            if followsNotesCount > 0, capabilities.contains(.macSharesAll) { ask(.notes(true)) }
            RemoteGuests.shared.lineIsBack(id)
            pressQueue.dropExpired(unsent: Self.unsureProblem)
            pressQueue.markSentAndResend { [weak self] in self?.ask($0) }
            beat(current)
        }
    }

    func saysItIsMutual() {
        guard machine.direct != nil, let host = machine.host, RemoteHost.shared.isStillAllowed(host) else { return }
        ask(.mutual(RemoteDirectCenter.shared.about))
    }

    func forgetThisMac(_ request: RemoteRequest = .forgetMe, _ done: @escaping () -> Void) {
        guard isOn, machine.direct != nil else { close(); return done() }
        whenForgotten = done
        ask(request)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.isForgotten() }
    }

    private func isForgotten() {
        guard let done = whenForgotten else { return }
        whenForgotten = nil
        close()
        done()
    }

    func isThere() {
        guard case .trouble = state, pipe == nil else { return }
        attempt = 0
        connect()
    }

    func networkChanged() {
        switch state {
        case .on: checkNow()
        case .trouble(let why) where triesAgain(why):
            attempt = 0
            if pipe != nil { letGo() }
            connect()
        case .off, .connecting, .waiting, .trouble: break
        }
    }

    private func checkNow() {
        let current = generation
        checkIsThere { [weak self] isThere in
            guard let self, !isThere, self.generation == current, self.isOn else { return }
            self.attempt = 0
            self.isSilent()
        }
    }

    func checkIsThere(_ done: @escaping (Bool) -> Void) {
        guard isOn else { return done(false) }
        checks.append(done)
        guard checks.count == 1 else { return }
        checkNumber += 1
        let current = checkNumber
        ask(.ping)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            MainActor.assumeIsolated { if let self, self.checkNumber == current { self.isThereNow(false) } }
        }
    }

    private func isThereNow(_ isThere: Bool) {
        let waiting = checks
        checks = []
        waiting.forEach { $0(isThere) }
    }

    private func isSilent() {
        let line = (pipe as? RemoteDirectPipe)?.line
        stop(.lost)
        if let line { RemoteDirectCenter.shared.isDead(line) }
    }

    private func stop(_ why: RemoteTrouble) {
        letGo()
        settle(why)
    }

    private func fail(_ why: RemoteTrouble, generation current: Int) {
        guard generation == current else { return }
        letGo()
        settle(why)
    }

    private func settle(_ why: RemoteTrouble) {
        if projects != nil, staleSince == nil { staleSince = Date() }
        let wasOn = isOn
        state = .trouble(why)
        if wasOn { RemoteMachines.shared.update(id) { $0.lastSeen = lastHeard } }
        guard triesAgain(why) else {
            pressQueue.finishAll(unsent: Self.unsureProblem)
            return
        }
        guard setupKey == nil, RemoteMachines.shared.machine(id) != nil else { return }
        attempt += 1
        let wait = RemoteReconnectPolicy.mac.retryDelay(attempt: attempt)
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.connect() } }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        dropOldPresses()
    }

    private func triesAgain(_ why: RemoteTrouble) -> Bool {
        RemoteReconnectPolicy.mac.triesAgain(why, hasSeen: RemoteMachines.shared.machine(id)?.lastSeen != nil, isSetup: setupKey != nil)
    }

    private func letGo() {
        generation += 1
        stall?.cancel()
        stall = nil
        settingsProjects = [:]
        let pendingChecks = checks
        checks = []
        if !pendingChecks.isEmpty { DispatchQueue.main.async { pendingChecks.forEach { $0(false) } } }
        folderAsks.cancelAll(with: .failure(.lost))
        settingsAsks.cancelAll(with: nil)
        noteAsks.cancelAll(with: nil)
        artifactAsks.cancelAll(with: RemoteArtifact(.later))
        mediaAsks.cancelAll(with: RemoteMedia(.offline))
        fileAsks.cancelAll(with: RemoteFileState(have: 0, problem: "The connection dropped."))
        let old = pipe
        pipe = nil
        handshake = nil
        old?.onLine = nil
        old?.onErrorText = nil
        old?.onEnd = nil
        old?.close()
        RemoteOwnKeyFiles.remove(id)
        keyFiles = nil
        bytes.lineEnded()
        RemotePages.shared.lineEnded(id)
        RemoteGuests.shared.lineEnded(id)
    }

    private func ended(_ code: Int32, _ text: String, _ current: Int) {
        guard generation == current else { return }
        let trouble = RemoteTrouble(exitCode: code, errorText: text, wasConnected: isOn)
        if case .waiting = state { return stop(.lost) }
        if !isOn, !addresses.isEmpty {
            note(trouble)
            pipe = nil
            guard !hasAnswered else { return stop(trouble) }
            return tryNextAddress(current)
        }
        guard !isOn, firstTrouble != nil else { return stop(trouble) }
        note(trouble)
        stop(isElsewhere && machine.direct == nil ? .unreachable : firstTrouble ?? trouble)
    }

    private func note(_ trouble: RemoteTrouble) {
        firstTrouble = firstTrouble ?? trouble
        if [.unreachable, .unknownName].contains(trouble), RemoteMachines.shared.machine(id)?.lastSeen != nil { isElsewhere = true }
    }

    private func watchForSilence(_ current: Int, seconds: TimeInterval) {
        stall?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current, case .connecting = self.state else { return }
                self.stop(.unreachable)
            }
        }
        stall = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func beat(_ current: Int) {
        stall?.cancel()
        let asked = Date()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current, self.isOn else { return }
                if self.lastHeard < asked { return self.isSilent() }
                self.beat(current)
            }
        }
        stall = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current, self.isOn else { return }
                self.pipe?.send(RemoteWire.line(RemoteRequest.ping))
                DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
            }
        }
    }

    func wake() {
        if case .trouble(let why) = state, !triesAgain(why) { return }
        if isOn { return }
        attempt = 0
        if pipe != nil { letGo() }
        connect()
    }

    func tryNow() {
        guard case .trouble(let why) = state, triesAgain(why), pipe == nil else { return }
        attempt = max(0, attempt - 1)
        connect()
    }

    func sleep() {
        guard isOn else { return }
        letGo()
        staleSince = Date()
        state = .trouble(.lost)
    }

    func close() {
        retry?.cancel()
        retry = nil
        letGo()
        pressQueue.finishAll(unsent: Self.unsureProblem)
        state = .off
    }

    // MARK: What that Mac says

    private func take(_ line: Data) {
        lastHeard = Date()
        isThereNow(true)
        guard let event = session.decode(line, onGap: { keys in
            for key in keys { ask(.watch(chat: key, have: nil)) }
        }) else { return }
        switch event {
        case .projects(let new):
            projects = new.projects
            let wasSharingAll = capabilities.contains(.macSharesAll)
            capabilities = new.capabilities
            agents = new.agents
            chatList = new.chats
            if !wasSharingAll, capabilities.contains(.macSharesAll), followsNotesCount > 0 { ask(.notes(true)) }
            if let about = new.about {
                let kind = RemoteMachineKind(said: about.kind).rawValue, route = about.route?.cleaned
                machine.kind = kind
                if machine.direct != nil, let route { machine.direct = route.keepingTailscale(of: machine.direct) }
                RemoteMachines.shared.update(id) { $0.kind = kind; if $0.direct != nil, let route { $0.direct = route.keepingTailscale(of: $0.direct) } }
            }
            linuxProgram = new.linuxProgram
            machine.isLinux = new.linuxProgram == nil ? nil : true
            let known = new.projects.map { RemoteMachine.KnownProject(id: $0.id, name: $0.name, icon: $0.icon.flatMap { $0.utf8.count > 4_000 ? nil : $0 }) }
            RemoteMachines.shared.update(id) { [isLinux = machine.isLinux] in $0.projects = known; $0.isLinux = isLinux }
            onChange?()
            RemoteMachines.shared.changed()
        case .chat(let chat):
            if session.receive(chat) { noteChat(chat.id, change: nil) }
        case .changed(let change):
            switch session.apply(change) {
            case .ignored: break
            case .applied: noteChat(change.chat, change: change)
            case .needsResync(let key): ask(.watch(chat: key, have: nil))
            }
        case .gone(let key):
            session.markGone(key)
            noteChat(key, change: nil)
        case .done(let id, let problem): pressQueue.finish(id, problem: problem)
        case .folders(let id, let folders): folderAsks.resolve(id, with: .success(folders))
        case .options(let new): postScoped(Self.optionsDidChange, chat: new.chat, agent: new.agent) { options[$0] = new }
        case .commands(let new): postScoped(Self.optionsDidChange, chat: new.chat, agent: new.agent) { commands[$0] = new }
        case .usage(let new): postScoped(Self.usageDidChange, chat: new.chat, agent: new.agent) { usage[$0] = new }
        case .notes(let new):
            notes = new
            NotificationCenter.default.post(name: Self.notesDidChange, object: self)
        case .note(let id, let text): noteAsks.resolve(id, with: text)
        case .projectSettings(let id, let settings):
            if let project = settingsProjects.removeValue(forKey: id) {
                if let settings { projectSettings[project] = settings } else { projectSettings.removeValue(forKey: project) }
                NotificationCenter.default.post(name: Self.settingsDidChange, object: self, userInfo: ["project": project])
            }
            settingsAsks.resolve(id, with: settings)
        case .projectSetup(let project, let settings):
            projectSettings[project] = settings
            NotificationCenter.default.post(name: Self.settingsDidChange, object: self, userInfo: ["project": project])
        case .artifacts(let project, let items):
            artifacts[project] = items
            NotificationCenter.default.post(name: Self.artifactsDidChange, object: self, userInfo: ["project": project])
        case .artifact(let id, let artifact): artifactAsks.resolve(id, with: artifact)
        case .artifactChanged(let artifact):
            NotificationCenter.default.post(name: Self.artifactsDidChange, object: self, userInfo: ["artifact": artifact])
        case .media(let id, let media): mediaAsks.resolve(id, with: media)
        case .mediaChanged(let chat):
            NotificationCenter.default.post(name: Self.mediaDidChange, object: self, userInfo: ["chat": chat])
        case .file(let id, let state): fileAsks.resolve(id, with: state)
        case .kitPicture(let key, let data, let isWhole):
            if let image = NSImage(data: data) {
                kitPictures[key] = (image, isWhole)
                NotificationCenter.default.post(name: Self.settingsDidChange, object: self, userInfo: ["kitPicture": key])
            }
        case .stream(let stream, let message): bytes.hear(message, on: stream)
        case .grants(let state):
            grants = state
            if !state.grants.terminal { terminals = [] }
            onChange?()
            RemoteMachines.shared.changed()
        case .terminals(let list):
            terminals = RemoteTerminal.list(list)
            RemoteMachines.shared.changed()
        case .port(let stream, let message): RemotePages.shared.hear(message, on: stream, of: id)
        case .browse(let step, let chat, let agent, let text): RemoteGuests.shared.browse(step, chat: chat, agent: agent, step: text, from: id)
        case .stopBrowsing(let step): RemoteGuests.shared.stop(step, from: id)
        case .browsingDone(let chat): RemoteGuests.shared.chatEnded(chat, on: id)
        case .browsingOpen(let chats): RemoteGuests.shared.keep(only: chats, on: id)
        case .signIn, .plugins, .alerts, .update, .settings, .keyChanged, .pong: break
        case .ended(let why):
            if whenForgotten != nil { return isForgotten() }
            stop(.init(why))
        }
    }

    private func postScoped(_ name: Notification.Name, chat: UUID?, agent: String, store: (String) -> Void) {
        let key = chat?.uuidString ?? agent
        store(key)
        NotificationCenter.default.post(name: name, object: self, userInfo: ["key": key, "chat": chat as Any, "agent": agent])
    }

    private func noteChat(_ key: UUID, change: RemoteChatChange?) {
        NotificationCenter.default.post(name: Self.chatDidChange, object: self, userInfo: ["chat": key, "change": change as Any])
    }

    var mayComeBackSoon: Bool {
        switch state {
        case .connecting, .on: true
        case .trouble(let why): attempt <= 2 && triesAgain(why)
        case .off, .waiting: false
        }
    }

    func say(_ request: RemoteRequest) { ask(request) }
    private func ask(_ request: RemoteRequest) { if isOn { pipe?.send(RemoteWire.line(request)) } }

    // MARK: Chats on screen

    func watch(_ chat: UUID) { if session.watch(chat) { ask(.watch(chat: chat, have: nil)) } }

    func unwatch(_ chat: UUID) {
        guard session.unwatch(chat) else { return }
        options[chat.uuidString] = nil
        commands[chat.uuidString] = nil
        usage[chat.uuidString] = nil
        ask(.unwatch(chat: chat))
    }

    // MARK: Options, commands, usage, settings, notes, artifacts, media & files

    func options(for chat: UUID?, agent: String?) -> RemoteOptions? {
        if let chat, let live = options[chat.uuidString] { return live }
        return agent.flatMap { options[$0] }
    }

    func commands(for chat: UUID?, agent: String?) -> [RemoteAgentCommand] {
        if let chat, let live = commands[chat.uuidString]?.commands { return live }
        return agent.flatMap { commands[$0]?.commands } ?? []
    }

    func chatUsage(for chat: UUID) -> RemoteUsage? { usage[chat.uuidString] }
    func limits(for agent: String) -> RemoteUsage? { usage[agent] }

    func requestUsage() { if isOn, capabilities.contains(.macSharesAll) { ask(.usage) } }

    func followNotes() {
        followsNotesCount += 1
        if followsNotesCount == 1, isOn, capabilities.contains(.macSharesAll) { ask(.notes(true)) }
    }

    func unfollowNotes() {
        guard followsNotesCount > 0 else { return }
        followsNotesCount -= 1
        if followsNotesCount == 0, isOn, capabilities.contains(.macSharesAll) { ask(.notes(false)) }
    }

    func fetchNote(owner: UUID, file: String, done: @escaping (String?) -> Void) {
        guard isOn, capabilities.contains(.macSharesAll) else { return done(nil) }
        noteAsks.register(timeoutSeconds: 15, fallback: nil, send: { ask(.note(id: $0, owner: owner, file: file)) }, done: done)
    }

    func fetchProjectSettings(_ project: UUID, done: @escaping (RemoteProjectSettings?) -> Void) {
        guard isOn, capabilities.contains(.macSharesAll) else { return done(nil) }
        #if DEBUG
        if let testSettingsFetcher { return testSettingsFetcher(project, done) }
        #endif
        let id = UUID().uuidString
        settingsProjects[id] = project
        settingsAsks.register(id: id, timeoutSeconds: 20, fallback: nil, send: { ask(.projectSettings(id: $0, project: project)) }) { [weak self] settings in
            self?.settingsProjects.removeValue(forKey: id)
            done(settings)
        }
    }

    func fetchArtifact(_ askRequest: RemoteArtifactAsk, in place: UUID, done: @escaping (RemoteArtifact) -> Void) {
        guard isOn, capabilities.contains(.macSharesAll) else { return done(RemoteArtifact(.later)) }
        artifactAsks.register(timeoutSeconds: 25, fallback: RemoteArtifact(.later), send: { ask(.artifact(id: $0, chat: place, askRequest)) }, done: done)
    }

    func fetchMedia(_ askRequest: RemoteMediaAsk, in chat: UUID, done: @escaping (RemoteMedia) -> Void) {
        guard isOn, capabilities.contains(.macSharesAll) else { return done(RemoteMedia(.offline)) }
        mediaAsks.register(timeoutSeconds: 25, fallback: RemoteMedia(.offline), send: { ask(.media(id: $0, chat: chat, askRequest)) }, done: done)
    }

    func uploadFile(_ data: Data, name: String, fileID: UUID, progress: ((Double) -> Void)? = nil, done: @escaping (String?) -> Void) {
        guard isOn, capabilities.contains(.macSharesAll) else { return done("\(self.name) doesn\u{2019}t accept files from another Mac yet.") }
        guard data.count <= RemoteWire.maxSentFileBytes else { return done("\(name) is too big to send.") }
        let total = data.count
        func sendPart(from offset: Int) {
            guard isOn else { return done("The connection dropped.") }
            let end = min(total, offset + RemoteWire.maxPartBytes)
            let chunk = offset < end ? data.subdata(in: offset..<end) : Data()
            fileAsks.register(timeoutSeconds: 30, fallback: RemoteFileState(have: 0, problem: "Timed out sending \(name)."),
                              send: { ask(.file(id: $0, RemoteFilePart(file: fileID, name: name, total: total, from: offset, data: chunk))) }) { [weak self] state in
                if let problem = state.problem { return done(problem) }
                progress?(total == 0 ? 1 : Double(state.have) / Double(total))
                if state.have >= total { return done(nil) }
                guard state.have > offset || (offset == 0 && state.have == 0 && chunk.isEmpty) else {
                    return done("\(self?.name ?? "That Mac") couldn\u{2019}t take \(name).")
                }
                sendPart(from: state.have)
            }
        }
        sendPart(from: 0)
    }

    func saySeen(_ chat: UUID) { if isOn { ask(.seen(chat: chat)) } }

    // MARK: Presses & folders

    func press(_ make: (_ id: String) -> RemoteRequest, done: @escaping (String?) -> Void) {
        guard isOn else { return done("\(name) isn\u{2019}t reachable now.") }
        let id = UUID().uuidString
        let request = make(id)
        #if DEBUG
        if let testPressHandler { return testPressHandler(request, done) }
        #endif
        pressQueue.enqueue(id: id, request: request, delivery: .sent, done: done)
        ask(request)
    }

    func folders(_ path: String?, done: @escaping (Result<RemoteFolders, RemoteTrouble>) -> Void) {
        guard isOn else { return done(.failure(.lost)) }
        folderAsks.register(timeoutSeconds: 20, fallback: .failure(.unreachable), send: { ask(.folders(id: $0, path: path)) }, done: done)
    }

    private func dropOldPresses() {
        pressQueue.dropExpired(unsent: Self.unsureProblem)
        guard !pressQueue.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + RemotePressQueue.lifetime) { [weak self] in
            MainActor.assumeIsolated { if self?.isOn == false { self?.dropOldPresses() } }
        }
    }
}

/// Which addresses take a connection to SSH's port right now, those that answered first in front.
enum RemoteKnock {
    static func answering(_ addresses: [String], seconds: TimeInterval = 4) async -> [String] {
        guard RemoteDirectCenter.mayUseTheNetwork else { return [] }
        return await withTaskGroup(of: String?.self) { group in
            for address in addresses { group.addTask { await answers(address, seconds: seconds) ? address : nil } }
            var found: [String] = []
            for await address in group {
                guard let address else { continue }
                found.append(address)
                group.cancelAll()
                break
            }
            return found.isEmpty ? [] : found + addresses.filter { !found.contains($0) }
        }
    }

    nonisolated private static func answers(_ address: String, seconds: TimeInterval) async -> Bool {
        let connection = NWConnection(host: NWEndpoint.Host(address), port: 22, using: .tcp)
        defer { connection.cancel() }
        let states = AsyncStream<Bool> { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.yield(true); continuation.finish()
                case .failed, .cancelled: continuation.yield(false); continuation.finish()
                case .setup, .preparing, .waiting: break
                @unknown default: break
                }
            }
            continuation.onTermination = { _ in connection.cancel() }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.yield(false); continuation.finish() }
        }
        for await answer in states { return answer }
        return false
    }
}
