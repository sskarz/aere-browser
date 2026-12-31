//
//  RemoteMachineLink.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The connection to one Mac: it starts `ssh`, proves this Mac's key, and keeps what
//  that Mac says (its projects, the chats on screen here). It connects again by itself when the connection dropped, and
//  after sleep; not when that Mac said no. What is shown stays as it was meanwhile.
//
//  A press (a message, an answer) that got no answer before the connection dropped is sent again with the same id once it is
//  back: that Mac does it once.
//

import AereAgentKit
import AppKit
import Foundation
import Network

@MainActor
final class RemoteMachineLink {
    enum State: Equatable {
        case off
        /// `isAgain`: it was reached before, so nothing to announce.
        case connecting(isAgain: Bool)
        /// That Mac asks its person: both show these digits.
        case waiting(code: String)
        case on
        case trouble(RemoteTrouble)
    }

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
    /// What the remote host advertised in its latest `RemoteProjects`.
    struct Capabilities: Equatable, Sendable {
        var macSharesAll = false
        var takesPicks = false
        var takesEdits = false
        var takesPins = false
        var takesFiles = false
        var startsThreads = false
        var makesProjects = false
        var changesProjects = false
        var setsUpProjects = false
        var showsMedia = false
        var showsArtifacts = false
        var listsArtifacts = false
        var saysUsage = false
        var keepsNotes = false
        var switchesAgents = false
        var switchesProjectAgents = false
        var makesFolders = false
        var takesFreeModes = false
        var takesFolders = false
        var changesDesigns = false
        var pinsArtifacts = false

        init() {}
        init(_ projects: RemoteProjects) {
            macSharesAll = projects.macSharesAll ?? false
            takesPicks = projects.takesPicks ?? false
            takesEdits = projects.takesEdits ?? false
            takesPins = projects.takesPins ?? false
            takesFiles = projects.takesFiles ?? false
            startsThreads = projects.startsThreads ?? false
            makesProjects = projects.makesProjects ?? false
            changesProjects = projects.changesProjects ?? false
            setsUpProjects = projects.setsUpProjects ?? false
            showsMedia = projects.showsMedia ?? false
            showsArtifacts = projects.showsArtifacts ?? false
            listsArtifacts = projects.listsArtifacts ?? false
            saysUsage = projects.saysUsage ?? false
            keepsNotes = projects.keepsNotes ?? false
            switchesAgents = projects.switchesAgents ?? false
            switchesProjectAgents = projects.switchesProjectAgents ?? false
            makesFolders = projects.makesFolders ?? false
            takesFreeModes = projects.takesFreeModes ?? false
            takesFolders = projects.takesFolders ?? false
            changesDesigns = projects.changesDesigns ?? false
            pinsArtifacts = projects.pinsArtifacts ?? false
        }
    }

    /// Its Aere can open the sites that run there on this Mac (`RemotePages`).
    private(set) var opensPorts = false
    /// Capabilities advertised by the host; `macSharesAll` distinguishes hosts that answer desktop Macs for options/settings/notes/artifacts.
    private(set) var capabilities = Capabilities()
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
    /// It just started and doesn't know its agents yet: `agents` is empty for now.
    private(set) var looksForAgents = false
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
    private(set) var chats: [UUID: RemoteChat] = [:]
    /// Not there any more.
    private(set) var gone: Set<UUID> = []

    /// The guide listens here.
    var onChange: (() -> Void)?
    /// A chat on screen changed; nil: which part isn't known, or it is gone.
    static let chatDidChange = Notification.Name("aere.remoteMachineLink.chatDidChange")
    static let optionsDidChange = Notification.Name("aere.remoteMachineLink.optionsDidChange")
    static let usageDidChange = Notification.Name("aere.remoteMachineLink.usageDidChange")
    static let notesDidChange = Notification.Name("aere.remoteMachineLink.notesDidChange")
    static let artifactsDidChange = Notification.Name("aere.remoteMachineLink.artifactsDidChange")
    static let settingsDidChange = Notification.Name("aere.remoteMachineLink.settingsDidChange")
    static let mediaDidChange = Notification.Name("aere.remoteMachineLink.mediaDidChange")

    private var watching: [UUID: Int] = [:]
    private var pipe: (any RemotePipe)?
    private var handshake: RemoteDeviceHandshake?
    private var attempt = 0
    private var generation = 0
    private var retry: DispatchWorkItem?
    private var stall: DispatchWorkItem?
    /// Addresses of a Mac set up with a link that are still to be tried.
    private var addresses: [String] = []
    private var firstTrouble: RemoteTrouble?
    /// One of its addresses couldn't be reached at all, so another machine that answered at a second one says nothing about it.
    private var isElsewhere = false
    private var expected = 1
    /// The key from a setup link, until this Mac's own is registered (the guide).
    var setupKey: RemoteSSHKey?
    /// It is being connected (`RemotePairing`): what is known of it before its key is. Nil once it is in the list.
    struct Pairing {
        var sign: String?
        var place: NWEndpoint?
    }
    var pairing: Pairing?
    private var whenForgotten: (() -> Void)?

    private struct Press {
        var request: RemoteRequest
        var at: Date
        var done: (String?) -> Void
    }
    private var presses: [String: Press] = [:]
    private var pressOrder: [String] = []
    /// A press isn't sent again after this long: the person has moved on, and so may that chat have.
    private static let pressLifetime: TimeInterval = 120
    static let unsureProblem = "The connection dropped, so it may not have arrived. Look at the chat before you try again."

    init(machine: RemoteMachine) {
        id = machine.id
        self.machine = machine
    }

    /// It runs Linux, which it says itself only once it let this Mac in.
    func noteLinux() { machine.isLinux = true }

    var isOn: Bool { state == .on }
    var name: String { RemoteMachines.shared.machine(id)?.name ?? machine.name }

    /// Its projects, or their names from the last time.
    var shownProjects: [RemoteProject] {
        projects ?? (RemoteMachines.shared.machine(id)?.projects ?? []).map { RemoteProject(id: $0.id, name: $0.name, icon: $0.icon) }
    }

    func project(_ id: UUID) -> RemoteProject? { shownProjects.first { $0.id == id } }

    #if DEBUG
    var testFollowsNotesCount: Int { followsNotesCount }
    var testSettingsFetcher: ((UUID, @escaping (RemoteProjectSettings?) -> Void) -> Void)?
    var testPressHandler: ((RemoteRequest, @escaping (String?) -> Void) -> Void)?
    func setStateForTesting(isOn: Bool, macSharesAll: Bool? = nil) {
        if let macSharesAll { capabilities.macSharesAll = macSharesAll }
        state = isOn ? .on : .off
    }
    func seedProjectSettingsForTesting(project: UUID, name: String = "Aere", settings: RemoteProjectSettings,
                                       isMuted: Bool? = nil, tokenTotals: RemoteUsage.TokenTotals? = nil,
                                       isOn: Bool = false, macSharesAll: Bool = true, notes: RemoteNotes? = nil) {
        capabilities.macSharesAll = macSharesAll
        projects = [RemoteProject(id: project, name: name, isMuted: isMuted, tokenTotals: tokenTotals)]
        projectSettings[project] = settings
        if let notes { self.notes = notes }
        state = isOn ? .on : .off
    }
    #endif

    // MARK: Connecting

    /// Now, also when it waits to try again by itself.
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
    private(set) var identity: RemoteIdentity?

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
        // Its key is gone (this Mac was restored from a backup, say): only a new link helps.
        guard let key else { return fail(.keyRefused, generation: current) }
        // Which of its addresses answers now depends on where this Mac is: all are knocked at together.
        let answering = await RemoteKnock.answering(route.addresses)
        guard generation == current else { return }
        guard let files = RemoteOwnKeyFiles.write(key, route: route, machine: id) else {
            return fail(.other("Aere couldn\u{2019}t write the key for this Mac to disk."), generation: current)
        }
        keyFiles = files
        // None: the first still says why.
        addresses = answering.isEmpty ? Array(route.addresses.prefix(1)) : answering
        tryNextAddress(current)
    }
    private var keyFiles: (key: String, knownHosts: String)?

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
        expected = 1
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
            // `ssh` waits for it by itself and goes on.
            self.state = .trouble(.tailscaleCheck(url))
        }
        pipe.onEnd = { [weak self] code, text in self?.ended(code, text, current) }
        if let direct = pipe as? RemoteDirectPipe {
            // Which line it is belongs to what both sides sign.
            direct.onOpen = { [weak self] binding in
                guard let self, self.generation == current else { return }
                self.watchForSilence(current, seconds: 40)
                greet(binding)
            }
            direct.onTrouble = { [weak self] why in
                guard let self, self.generation == current else { return }
                guard !self.isOn, self.pairing == nil, [.unreachable, .nothingAnswers].contains(why), let target = self.machine.address.flatMap({ RemoteTarget($0) }),
                      let arguments = RemoteSSH.arguments(for: target, helperPath: self.machine.helperPath) else { return self.stop(self.isOn ? .lost : why) }
                // It was opened over the person's own SSH before, which may know a way from here that a direct line doesn't (a VPN, a jump host).
                self.firstTrouble = why
                self.pipe = nil
                self.run(RemoteSSHPipe(arguments: arguments), current)
            }
            // Before `start`, which may find a line at once. macOS may ask the person first.
            watchForSilence(current, seconds: pairing == nil ? 40 : RemoteDialer.patience + 20)
            return direct.start()
        }
        pipe.start()
        greet(nil)
        watchForSilence(current, seconds: 40)
    }

    private var handshakeIsOpen: Bool {
        switch state {
        case .connecting: true
        case .trouble(.tailscaleCheck): true
        default: false
        }
    }

    private func receive(_ line: Data, _ current: Int) {
        guard generation == current else { return }
        if isOn { return take(line) }
        // What a shell's start-up files print comes first: only a line of the handshake counts.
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
            // What the addresses before this one said is over.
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
            // Only what was missed, if that Mac still knows it.
            for key in watching.keys { pipe?.send(RemoteWire.line(RemoteRequest.watch(chat: key, have: chats[key]?.mark))) }
            if followsNotesCount > 0, capabilities.macSharesAll { ask(.notes(true)) }
            RemoteGuests.shared.lineIsBack(id)
            sendWaitingPresses()
            beat(current)
        }
    }

    /// (Direct connection) That Mac may open this one too, as far as this one knows: it is told, with where this one is.
    func saysItIsMutual() {
        guard machine.direct != nil, let host = machine.host, RemoteHost.shared.isStillAllowed(host) else { return }
        ask(.mutual(RemoteDirectCenter.shared.about))
    }

    /// (Direct connection) That Mac is to forget this one, or to ask its person again. `done`: it heard it, or isn't there.
    func forgetThisMac(_ request: RemoteRequest = .forgetMe, _ done: @escaping () -> Void) {
        guard isOn, machine.direct != nil else {
            close()
            return done()
        }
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

    /// (Direct connection) That Mac came here by itself, so there is a way to it, and it knows this one.
    func isThere() {
        guard case .trouble = state, pipe == nil else { return }
        attempt = 0
        connect()
    }

    /// Another network, or a VPN that came or went: what was on may be dead, and what couldn't be reached may be there now.
    func networkChanged() {
        switch state {
        case .on: checkNow()
        case .trouble(let why) where triesAgain(why):
            attempt = 0
            if pipe != nil { letGo() }
            connect()
        default: break
        }
    }

    /// Is it still there? Known within seconds, not with the next beat.
    private func checkNow() {
        let current = generation
        checkIsThere { [weak self] isThere in
            guard let self, !isThere, self.generation == current, self.isOn else { return }
            self.attempt = 0
            self.isSilent()
        }
    }

    /// Asks that Mac for a sign of life. `done` with false after six seconds without one, and at once when the connection ends.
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
    private var checks: [(Bool) -> Void] = []
    /// Which of them the six seconds belong to.
    private var checkNumber = 0

    private func isThereNow(_ isThere: Bool) {
        let waiting = checks
        checks = []
        waiting.forEach { $0(isThere) }
    }

    /// Nothing comes any more. The line under it counts as open until the system gives up on it: no try after this one gets it again.
    private func isSilent() {
        let line = (pipe as? RemoteDirectPipe)?.line
        stop(.lost)
        if let line { RemoteDirectCenter.shared.isDead(line) }
    }

    /// Ends this try and says why; tries again later where that can help.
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
        // (The state first: whoever hears of the other change must not take the line for one that is there.)
        let wasOn = isOn
        state = .trouble(why)
        if wasOn { RemoteMachines.shared.update(id) { $0.lastSeen = lastHeard } }
        guard triesAgain(why) else { return finishPresses(Self.unsureProblem) }
        guard setupKey == nil, RemoteMachines.shared.machine(id) != nil else { return }
        // 2, 4, 8 … seconds, then every five minutes.
        attempt += 1
        let wait = min(300, pow(2, Double(min(attempt, 9))))
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.connect() } }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        dropOldPresses()
    }

    /// A Mac that was open before may be fine again by itself after most things: this one is on another network, where a
    /// stranger has its address, or that Aere was just closing.
    private func triesAgain(_ why: RemoteTrouble) -> Bool {
        if why.triesAgain { return true }
        guard setupKey == nil, RemoteMachines.shared.machine(id)?.lastSeen != nil else { return false }
        return switch why {
        case .hostKeyChanged, .other, .tryLater, .remoteLoginOff: true
        default: false
        }
    }

    private func letGo() {
        generation += 1
        stall?.cancel()
        stall = nil
        let asked = lookings
        lookings = [:]
        let askedSettings = settingsLookings
        settingsLookings = [:]
        settingsProjects = [:]
        let askedNotes = noteLookings
        noteLookings = [:]
        let askedArtifacts = artifactLookings
        artifactLookings = [:]
        let askedMedia = mediaLookings
        mediaLookings = [:]
        let askedFiles = fileLookings
        fileLookings = [:]
        // After whatever ended it was said: that is the better reason.
        let checks = checks
        self.checks = []
        if !checks.isEmpty { DispatchQueue.main.async { checks.forEach { $0(false) } } }
        asked.values.forEach { $0(.failure(.lost)) }
        askedSettings.values.forEach { $0(nil) }
        askedNotes.values.forEach { $0(nil) }
        askedArtifacts.values.forEach { $0(RemoteArtifact(.later)) }
        askedMedia.values.forEach { $0(RemoteMedia(.offline)) }
        askedFiles.values.forEach { $0(RemoteFileState(have: 0, problem: "The connection dropped.")) }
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
            // Another of its addresses may be the right one. What the first said is the best reason if none is.
            note(trouble)
            pipe = nil
            guard !hasAnswered else { return stop(trouble) }
            return tryNextAddress(current)
        }
        // The connection that was on, or the only address there is.
        guard !isOn, firstTrouble != nil else { return stop(trouble) }
        note(trouble)
        // What the direct way said is the better reason: the old address may be long out of date.
        stop(isElsewhere && machine.direct == nil ? .unreachable : firstTrouble ?? trouble)
    }

    private func note(_ trouble: RemoteTrouble) {
        firstTrouble = firstTrouble ?? trouble
        if [.unreachable, .unknownName].contains(trouble), RemoteMachines.shared.machine(id)?.lastSeen != nil { isElsewhere = true }
    }

    /// Nothing came for `seconds` before the handshake was done.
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

    /// Every half minute: a dead connection is noticed even where `ssh` doesn't.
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
    private var lastHeard = Date.distantPast

    /// The Mac woke up: the old connection is most likely dead.
    func wake() {
        if case .trouble(let why) = state, !triesAgain(why) { return }
        if isOn { return }
        attempt = 0
        if pipe != nil { letGo() }
        connect()
    }

    /// The person wants something from there now: the next try doesn't wait its turn. The waiting time stays as it was, for a Mac
    /// that is really away.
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

    /// The person took it off the list, or Aere quits.
    func close() {
        retry?.cancel()
        retry = nil
        letGo()
        finishPresses(Self.unsureProblem)
        state = .off
    }

    // MARK: What that Mac says

    private func take(_ line: Data) {
        lastHeard = Date()
        // Whatever it says: a long chat may be on its way before the answer.
        isThereNow(true)
        guard let numbered = RemoteWire.read(RemoteNumbered.self, from: line) else { return }
        // Over one connection none can go missing; if one did, everything on screen is asked for again.
        if numbered.n != expected { for key in watching.keys { ask(.watch(chat: key, have: nil)) } }
        expected = numbered.n + 1
        guard let event = numbered.event else { return }
        switch event {
        case .projects(let new):
            projects = new.projects
            opensPorts = new.opensPorts ?? false
            let wasSharingAll = capabilities.macSharesAll
            capabilities = Capabilities(new)
            agents = new.agents
            looksForAgents = new.looksForAgents ?? false
            chatList = new.chats
            if !wasSharingAll, capabilities.macSharesAll, followsNotesCount > 0 { ask(.notes(true)) }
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
            guard watching[chat.id] != nil else { return }
            gone.remove(chat.id)
            chats[chat.id] = chat
            noteChat(chat.id, change: nil)
        case .changed(let change):
            guard watching[change.chat] != nil else { return }
            guard var chat = chats[change.chat], chat.apply(change) else { return ask(.watch(chat: change.chat, have: nil)) }
            chats[change.chat] = chat
            noteChat(change.chat, change: change)
        case .gone(let key):
            chats[key] = nil
            gone.insert(key)
            noteChat(key, change: nil)
        case .done(let id, let problem): finish(id, problem)
        case .folders(let id, let folders): lookings.removeValue(forKey: id)?(.success(folders))
        case .options(let new):
            let key = new.chat?.uuidString ?? new.agent
            options[key] = new
            NotificationCenter.default.post(name: Self.optionsDidChange, object: self, userInfo: ["key": key, "chat": new.chat as Any, "agent": new.agent])
        case .commands(let new):
            let key = new.chat?.uuidString ?? new.agent
            commands[key] = new
            NotificationCenter.default.post(name: Self.optionsDidChange, object: self, userInfo: ["key": key, "chat": new.chat as Any, "agent": new.agent])
        case .usage(let new):
            let key = new.chat?.uuidString ?? new.agent
            usage[key] = new
            NotificationCenter.default.post(name: Self.usageDidChange, object: self, userInfo: ["key": key, "chat": new.chat as Any, "agent": new.agent])
        case .notes(let new):
            notes = new
            NotificationCenter.default.post(name: Self.notesDidChange, object: self)
        case .note(let id, let text):
            noteLookings.removeValue(forKey: id)?(text)
        case .projectSettings(let id, let settings):
            if let project = settingsProjects.removeValue(forKey: id) {
                if let settings { projectSettings[project] = settings } else { projectSettings.removeValue(forKey: project) }
                NotificationCenter.default.post(name: Self.settingsDidChange, object: self, userInfo: ["project": project])
            }
            settingsLookings.removeValue(forKey: id)?(settings)
        case .projectSetup(let project, let settings):
            projectSettings[project] = settings
            NotificationCenter.default.post(name: Self.settingsDidChange, object: self, userInfo: ["project": project])
        case .artifacts(let project, let items):
            artifacts[project] = items
            NotificationCenter.default.post(name: Self.artifactsDidChange, object: self, userInfo: ["project": project])
        case .artifact(let id, let artifact):
            artifactLookings.removeValue(forKey: id)?(artifact)
        case .artifactChanged(let artifact):
            NotificationCenter.default.post(name: Self.artifactsDidChange, object: self, userInfo: ["artifact": artifact])
        case .media(let id, let media):
            mediaLookings.removeValue(forKey: id)?(media)
        case .mediaChanged(let chat):
            NotificationCenter.default.post(name: Self.mediaDidChange, object: self, userInfo: ["chat": chat])
        case .file(let id, let state):
            fileLookings.removeValue(forKey: id)?(state)
        case .kitPicture(let key, let data, let isWhole):
            if let image = NSImage(data: data) {
                kitPictures[key] = (image, isWhole)
                NotificationCenter.default.post(name: Self.settingsDidChange, object: self, userInfo: ["kitPicture": key])
            }
        case .stream(let stream, let message): bytes.hear(message, on: stream)
        case .grants(let state):
            // One that asked and got its yes goes on by itself.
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
        // To a phone only.
        case .signIn, .plugins, .alerts, .update, .settings, .keyChanged, .pong: break
        case .ended(let why):
            if whenForgotten != nil { return isForgotten() }
            stop(.init(why))
        }
    }

    private func noteChat(_ key: UUID, change: RemoteChatChange?) {
        NotificationCenter.default.post(name: Self.chatDidChange, object: self, userInfo: ["chat": key, "change": change as Any])
    }

    /// Worth a few seconds' wait for whoever needs it now.
    var mayComeBackSoon: Bool {
        switch state {
        case .connecting, .on: true
        case .trouble(let why): attempt <= 2 && triesAgain(why)
        case .off, .waiting: false
        }
    }

    /// For what is lost with the connection (`RemotePages`).
    func say(_ request: RemoteRequest) { ask(request) }

    private func ask(_ request: RemoteRequest) {
        guard isOn else { return }
        pipe?.send(RemoteWire.line(request))
    }

    // MARK: Chats on screen

    /// Every `watch` has its `unwatch`: two windows may show the same chat.
    func watch(_ chat: UUID) {
        watching[chat, default: 0] += 1
        if watching[chat] == 1 { ask(.watch(chat: chat, have: nil)) }
    }

    func unwatch(_ chat: UUID) {
        guard let count = watching[chat] else { return }
        if count > 1 { watching[chat] = count - 1; return }
        watching[chat] = nil
        chats[chat] = nil
        options[chat.uuidString] = nil
        commands[chat.uuidString] = nil
        usage[chat.uuidString] = nil
        gone.remove(chat)
        ask(.unwatch(chat: chat))
    }

    // MARK: Options, commands, usage, settings, notes, artifacts, media & files

    func options(for chat: UUID?, agent: String?) -> RemoteOptions? {
        if let chat, let live = options[chat.uuidString] { return live }
        if let agent { return options[agent] }
        return nil
    }

    func commands(for chat: UUID?, agent: String?) -> [RemoteAgentCommand] {
        if let chat, let live = commands[chat.uuidString]?.commands { return live }
        if let agent { return commands[agent]?.commands ?? [] }
        return []
    }

    func chatUsage(for chat: UUID) -> RemoteUsage? { usage[chat.uuidString] }
    func limits(for agent: String) -> RemoteUsage? { usage[agent] }

    func requestUsage() {
        guard isOn, capabilities.macSharesAll else { return }
        ask(.usage)
    }

    func followNotes() {
        followsNotesCount += 1
        if followsNotesCount == 1, isOn, capabilities.macSharesAll { ask(.notes(true)) }
    }

    func unfollowNotes() {
        guard followsNotesCount > 0 else { return }
        followsNotesCount -= 1
        if followsNotesCount == 0, isOn, capabilities.macSharesAll { ask(.notes(false)) }
    }

    func fetchNote(owner: UUID, file: String, done: @escaping (String?) -> Void) {
        guard isOn, capabilities.macSharesAll else { return done(nil) }
        let id = UUID().uuidString
        noteLookings[id] = done
        ask(.note(id: id, owner: owner, file: file))
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            MainActor.assumeIsolated { self?.noteLookings.removeValue(forKey: id)?(nil) }
        }
    }

    func fetchProjectSettings(_ project: UUID, done: @escaping (RemoteProjectSettings?) -> Void) {
        guard isOn, capabilities.macSharesAll else { return done(nil) }
        #if DEBUG
        if let testSettingsFetcher { return testSettingsFetcher(project, done) }
        #endif
        let id = UUID().uuidString
        settingsLookings[id] = done
        settingsProjects[id] = project
        ask(.projectSettings(id: id, project: project))
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated {
                self?.settingsProjects.removeValue(forKey: id)
                self?.settingsLookings.removeValue(forKey: id)?(nil)
            }
        }
    }

    func fetchArtifact(_ askRequest: RemoteArtifactAsk, in place: UUID, done: @escaping (RemoteArtifact) -> Void) {
        guard isOn, capabilities.macSharesAll else { return done(RemoteArtifact(.later)) }
        let id = UUID().uuidString
        artifactLookings[id] = done
        ask(.artifact(id: id, chat: place, askRequest))
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            MainActor.assumeIsolated { self?.artifactLookings.removeValue(forKey: id)?(RemoteArtifact(.later)) }
        }
    }

    func fetchMedia(_ askRequest: RemoteMediaAsk, in chat: UUID, done: @escaping (RemoteMedia) -> Void) {
        guard isOn, capabilities.macSharesAll else { return done(RemoteMedia(.offline)) }
        let id = UUID().uuidString
        mediaLookings[id] = done
        ask(.media(id: id, chat: chat, askRequest))
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            MainActor.assumeIsolated { self?.mediaLookings.removeValue(forKey: id)?(RemoteMedia(.offline)) }
        }
    }

    /// Uploads a file's bytes in `RemoteWire.maxPartBytes` chunks before naming `fileID` in `.send` / `.newChat`.
    func uploadFile(_ data: Data, name: String, fileID: UUID, progress: ((Double) -> Void)? = nil, done: @escaping (String?) -> Void) {
        guard isOn, capabilities.macSharesAll else { return done("\(self.name) doesn\u{2019}t accept files from another Mac yet.") }
        guard data.count <= RemoteWire.maxSentFileBytes else { return done("\(name) is too big to send.") }
        let total = data.count
        func sendPart(from offset: Int) {
            guard isOn else { return done("The connection dropped.") }
            let end = min(total, offset + RemoteWire.maxPartBytes)
            let chunk = offset < end ? data.subdata(in: offset..<end) : Data()
            let id = UUID().uuidString
            fileLookings[id] = { [weak self] state in
                if let problem = state.problem { return done(problem) }
                progress?(total == 0 ? 1 : Double(state.have) / Double(total))
                if state.have >= total { return done(nil) }
                // Avoid infinite loop if host rejects progress.
                guard state.have > offset || (offset == 0 && state.have == 0 && chunk.isEmpty) else {
                    return done("\(self?.name ?? "That Mac") couldn\u{2019}t take \(name).")
                }
                sendPart(from: state.have)
            }
            ask(.file(id: id, RemoteFilePart(file: fileID, name: name, total: total, from: offset, data: chunk)))
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                MainActor.assumeIsolated {
                    self?.fileLookings.removeValue(forKey: id)?(RemoteFileState(have: 0, problem: "Timed out sending \(name)."))
                }
            }
        }
        sendPart(from: 0)
    }

    /// The person looked at `chat` after its turn ended. Lost with the connection: then they look again.
    func saySeen(_ chat: UUID) { if isOn { ask(.seen(chat: chat)) } }

    // MARK: Presses

    /// Sends what the person did there. `done` gets the problem in plain words, or nil once that Mac did it.
    func press(_ make: (_ id: String) -> RemoteRequest, done: @escaping (String?) -> Void) {
        guard isOn else { return done("\(name) isn\u{2019}t reachable now.") }
        let press = UUID().uuidString
        let request = make(press)
        #if DEBUG
        if let testPressHandler { return testPressHandler(request, done) }
        #endif
        presses[press] = Press(request: request, at: Date(), done: done)
        pressOrder.append(press)
        ask(request)
    }

    /// The folders there. A question, not a press: it is asked again by whoever still wants to know.
    func folders(_ path: String?, done: @escaping (Result<RemoteFolders, RemoteTrouble>) -> Void) {
        guard isOn else { return done(.failure(.lost)) }
        let id = UUID().uuidString
        lookings[id] = done
        ask(.folders(id: id, path: path))
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated { self?.lookings.removeValue(forKey: id)?(.failure(.unreachable)) }
        }
    }
    private var lookings: [String: (Result<RemoteFolders, RemoteTrouble>) -> Void] = [:]
    private var settingsLookings: [String: (RemoteProjectSettings?) -> Void] = [:]
    private var settingsProjects: [String: UUID] = [:]
    private var noteLookings: [String: (String?) -> Void] = [:]
    private var artifactLookings: [String: (RemoteArtifact) -> Void] = [:]
    private var mediaLookings: [String: (RemoteMedia) -> Void] = [:]
    private var fileLookings: [String: (RemoteFileState) -> Void] = [:]

    private func finish(_ press: String, _ problem: String?) {
        pressOrder.removeAll { $0 == press }
        presses.removeValue(forKey: press)?.done(problem)
    }

    private func sendWaitingPresses() {
        dropOldPresses()
        for key in pressOrder { if let press = presses[key] { ask(press.request) } }
    }

    private func dropOldPresses() {
        for key in pressOrder where presses[key].map({ Date().timeIntervalSince($0.at) > Self.pressLifetime }) ?? true { finish(key, Self.unsureProblem) }
        guard !pressOrder.isEmpty else { return }
        // Also when that Mac isn't back by then.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pressLifetime) { [weak self] in
            MainActor.assumeIsolated { if self?.isOn == false { self?.dropOldPresses() } }
        }
    }

    private func finishPresses(_ problem: String) { for key in pressOrder { finish(key, problem) } }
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
                // One is enough to go on with; the others would only cost time.
                group.cancelAll()
                break
            }
            // The one that answered, then the rest in the link's order: the first may be another Mac on this network.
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
                // No way there now ("waiting"): it may come within the time.
                default: break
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
