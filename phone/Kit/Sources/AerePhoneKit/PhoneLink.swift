//
//  PhoneLink.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) One Mac, as the phone has it: the line to it, what it says, and what the person does there
//  (docs/features/iphone-app.md). The counterpart of `RemoteMachineLink` on a Mac, with the same rules: the Mac keeps
//  everything, a press is done once however often it is sent, and it counts only when that Mac says so.
//
//  Different on a phone: iOS stops the app soon after it leaves the screen, so the line is closed then (`sleep`) and made anew
//  when the app is back (`wake`), and changes of network are the normal case (`check`). A press made while the line is being
//  made waits for it.
//

import AereAgentKit
import AereAlertKit
import Foundation
import Observation

/// What a link is made with. The tests have their own.
public struct PhoneWorld: Sendable {
    public var keys: any PhoneKeys
    /// How this phone is called on the Macs.
    public var name: String
    /// What alerts open with. Apart from `keys`: the part of the app that reads alerts gets these only.
    public var alertKeys: any PhoneKeys
    public var pipe: @Sendable (PhoneRoute, Data) -> any PhonePipe
    /// To a Mac without SSH.
    public var direct: @MainActor @Sendable (PhoneDirectPlace) -> any PhonePipe
    /// How long a second of waiting takes.
    public var second: Double

    public init(keys: any PhoneKeys, alertKeys: any PhoneKeys = InMemoryPhoneKeys(), name: String, second: Double = 1,
                pipe: @escaping @Sendable (PhoneRoute, Data) -> any PhonePipe = { PhoneSSHPipe($0, key: $1) },
                direct: @escaping @MainActor @Sendable (PhoneDirectPlace) -> any PhonePipe = PhoneWorld.dial) {
        self.keys = keys
        self.alertKeys = alertKeys
        self.name = name
        self.second = second
        self.pipe = pipe
        self.direct = direct
    }

    public static let dial: @MainActor @Sendable (PhoneDirectPlace) -> any PhonePipe = { place in
        #if canImport(Network)
        PhoneDirectPipe { await PhoneDialer.line(to: place) }
        #else
        PhoneDirectPipe { .failure(.unreachable) }
        #endif
    }
}

@MainActor @Observable
public final class PhoneLink: Identifiable {
    public enum State: Equatable, Sendable {
        case off
        case connecting
        /// That Mac asks its person: both show these digits.
        case waiting(code: String)
        case on
        case trouble(RemoteTrouble)
    }

    /// A message on its way.
    public struct Outgoing: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let project: UUID
        /// Nil: the project's coordinator, which it may not have yet.
        public let chat: UUID?
        public let text: String
        /// Why it isn't there. Nil: on its way.
        public var problem: String?
        /// That Mac has it, and the chat with it is about to come.
        public internal(set) var isThere = false
        /// It is the first one of a new chat outside projects, which has the id `chat` there too.
        public internal(set) var startsChat: Bool?
        /// Whom that chat is with (`RemoteAgent.kind`). Nil: that Mac picks.
        var agent: String?
        /// Another one may have started that chat before: that the chat is there says nothing about this one.
        var isChanged: Bool?
        /// Sending it again as it is can't work.
        public var isTooLong: Bool { text.count > RemoteWire.maxMessageCharacters }

        private enum CodingKeys: String, CodingKey { case id, project, chat, text, problem, startsChat, agent, isChanged }
    }

    /// An answer that is being written.
    public struct Answer: Equatable, Sendable {
        public var picked: Set<Int>
        public var words: String
        public init(picked: Set<Int>, words: String) {
            self.picked = picked
            self.words = words
        }
    }

    /// What pages know it by. It stays when the Mac is set up again, though `mac` is a new one then.
    public nonisolated let id: UUID
    public internal(set) var mac: PhoneMac
    public private(set) var state: State = .off {
        didSet {
            switch state {
            case .trouble(let why): trouble = why
            case .on, .waiting: trouble = nil
            case .off, .connecting: break
            }
        }
    }
    /// Why it isn't on, also while it tries again by itself: the words on screen don't come and go with each try.
    public private(set) var trouble: RemoteTrouble?
    /// This connection has said what there is. Until then `mac.projects` is from the last time.
    public private(set) var isFresh = false
    /// The agents that are ready there, for a new chat. Nil: it hasn't said, or its Aere doesn't let a phone start one yet. Empty while
    /// `looksForAgents`: it just started there.
    public private(set) var agents: [RemoteAgent]?
    public private(set) var looksForAgents = false
    /// The chats on screen.
    public private(set) var chats: [UUID: RemoteChat] = [:]
    /// Not there any more.
    public private(set) var gone: Set<UUID> = []
    public private(set) var outgoing: [Outgoing] { didSet { onKeep?() } }
    /// What is written and not sent yet, by chat.
    private var drafts: [String: String] { didSet { onKeep?() } }
    /// The same for questions. Not kept with the app closed: some are secrets.
    @ObservationIgnored private var answers: [UUID: [String: Answers]] = [:]
    /// Those of one form, by question, so that going back and on again loses none.
    private struct Answers {
        var each: [Int: Answer] = [:]
        /// It was asked last. Another question may come between two of a form, or none for a moment.
        var asked = Date()
    }
    /// That Mac took this phone's own key: from now on it is one of the person's Macs. False only while it is being set up.
    public private(set) var isAdded: Bool
    /// The phone has no network at all.
    public internal(set) var isOffline = false
    private var hint: PhoneTroubleText.Hint?

    /// Whether that Mac can tell this phone when an agent needs the person. Nil: it hasn't said (an Aere from before that).
    public var canAlert: Bool? { offer?.isPossible }
    private var offer: RemoteAlertOffer?
    public var hasAlerts: Bool { mac.alertKey != nil }
    /// The person is turning them on.
    @ObservationIgnored private var wantsAlerts = false

    /// Something worth keeping changed (`mac`).
    @ObservationIgnored var onKeep: (() -> Void)?
    @ObservationIgnored var onAdded: (() -> Void)?

    @ObservationIgnored private let world: PhoneWorld
    /// While it is being set up: the link's ten-minute key, and the lasting one that Mac is asked to take.
    @ObservationIgnored private var setupKey: Data?
    @ObservationIgnored private let newKey: RemoteSSHKey?
    /// The Mac may have taken the new key though its answer got lost.
    @ObservationIgnored private var isKeySent = false
    @ObservationIgnored private var triesNewKey = false

    /// A Mac that was found and is being connected. Both people see the same digits and both say yes, in whatever order: a Mac that lets
    /// this phone in could still be another one than the person means.
    private struct Meeting {
        var sign: String
        /// The key it had when this phone knew it already: then no digits are needed.
        var known: String?
        var askedAgain = false
        /// It was told to ask its person, and a new line follows.
        var isLeaving = false
    }
    @ObservationIgnored private var meeting: Meeting?
    /// The digits both show, until it is added or over. Unlike `state`, also when that Mac's person was faster.
    public private(set) var digits: String?
    /// The person here pressed Yes. Now it is that Mac's turn.
    public private(set) var saidYes = false
    public var isDirect: Bool { mac.direct != nil }

    @ObservationIgnored private var pipe: (any PhonePipe)?
    @ObservationIgnored private var handshake: RemoteDeviceHandshake?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var heard = 0
    @ObservationIgnored private var expected = 1

    @ObservationIgnored private var watching: [UUID: Int] = [:]
    /// How many of a chat's newest entries are asked for.
    @ObservationIgnored private var most: [UUID: Int] = [:]
    /// Those whose earlier entries were asked for and haven't come yet.
    private var fetching: Set<UUID> = []
    public static let firstEntries = RemoteWire.endingEntries

    private struct Press {
        var request: RemoteRequest
        var at: Date
        var wasSent = false
        var done: (String?) -> Void
    }
    @ObservationIgnored private var presses: [String: Press] = [:]
    @ObservationIgnored private var order: [String] = []
    /// Not sent again after this long: the person has moved on, and so may that chat have.
    private static let pressLifetime: TimeInterval = 120

    /// A Mac this phone was let in by.
    public init(_ mac: PhoneMac, world: PhoneWorld) {
        id = mac.id
        var own = mac
        own.drafts = nil
        own.unsent = nil
        own.unstarted = nil
        unstarted = mac.unstarted ?? [:]
        self.mac = own
        self.world = world
        drafts = mac.drafts ?? [:]
        // The app was ended before that Mac said a word about it.
        outgoing = (mac.unsent ?? []).map { message in
            var message = message
            message.problem = message.problem ?? "It may not have arrived. Look at the chat before you try again."
            return message
        }
        newKey = nil
        isAdded = true
    }

    /// One that is being set up. `known`: the id it has here already.
    public init(setUp link: RemoteSetupLink, known: UUID? = nil, world: PhoneWorld) {
        let mac = PhoneMac(link)
        id = known ?? mac.id
        self.mac = mac
        self.world = world
        drafts = [:]
        outgoing = []
        unstarted = [:]
        setupKey = link.secret
        newKey = RemoteSSHKey()
        isAdded = false
    }

    /// One that was found on this network. `known`: as it is kept here already.
    init(meet found: PhoneFoundMac, known: PhoneMac?, world: PhoneWorld) {
        let mac = PhoneMac(found, known: known)
        id = known?.id ?? mac.id
        self.mac = mac
        self.world = world
        drafts = [:]
        outgoing = []
        unstarted = [:]
        newKey = nil
        meeting = Meeting(sign: found.sign, known: known?.host)
        isAdded = false
    }

    public var isOn: Bool { state == .on }
    public var name: String { mac.name }
    public var projects: [RemoteProject] { mac.projects }
    public func project(_ id: UUID) -> RemoteProject? { projects.first { $0.id == id } }
    public func thread(_ id: UUID) -> RemoteThread? { projects.lazy.flatMap(\.chats).first { $0.id == id } ?? plainChats?.first { $0.id == id } }

    /// The chats there outside projects, the one used last first, with those that are being started from here in front. Their project is
    /// `RemoteWire.noProject`. Nil: that Mac's Aere is too old to say.
    public var plainChats: [RemoteThread]? {
        guard let there = mac.chats else { return nil }
        func row(_ id: UUID, _ text: String, _ agent: String?, isOnItsWay: Bool) -> RemoteThread {
            RemoteThread(id: id, title: RemoteNames.oneLine(text, limit: 80), agent: agent ?? "", agentName: agents?.first { $0.kind == agent }?.name ?? "",
                         group: isOnItsWay ? "working" : "idle", line: isOnItsWay ? "Starting" : "Not sent")
        }
        let started = outgoing.reversed().compactMap { message in message.startsChat == true ? message.chat.map { row($0, message.text, message.agent, isOnItsWay: message.problem == nil) } : nil }
        let changed = unstarted.sorted { $0.key < $1.key }.compactMap { key, agent in
            UUID(uuidString: key).flatMap { id in drafts[key].map { row(id, $0, agent.isEmpty ? nil : agent, isOnItsWay: false) } }
        }
        return (started + changed).filter { new in !there.contains { $0.id == new.id } } + there
    }

    /// What is kept of it with the app closed.
    var kept: PhoneMac {
        var kept = mac
        kept.drafts = drafts.isEmpty ? nil : drafts
        let unsent = outgoing.filter { !$0.isThere }
        kept.unsent = unsent.isEmpty ? nil : unsent
        let changed = unstarted.filter { drafts[$0.key] != nil }
        kept.unstarted = changed.isEmpty ? nil : changed
        return kept
    }

    /// Set up again: what the person wrote here stays, and their alerts.
    func takeOver(_ old: PhoneLink) {
        // What was on its way there hears that it may not have arrived.
        old.sleep()
        drafts = old.drafts
        outgoing = old.undelivered + outgoing
        unstarted = old.unstarted
        mac.alertKey = old.mac.alertKey
        old.mac.alertKey = nil
    }

    /// What waits for the person there. Nothing while it can't be asked: it may have been answered at the Mac. Only the moment it takes
    /// to connect again, after a look at another app, doesn't count.
    public var needs: [PhoneNeed] {
        guard isFresh || (trouble == nil && mac.seen.map { Date().timeIntervalSince($0) < 600 } == true) else { return [] }
        return projects.flatMap { project in
            project.chats.filter { $0.group == "needsYou" }.map { PhoneNeed(mac: id, project: project, thread: $0) }
        } + (mac.chats ?? []).filter { $0.group == "needsYou" }.map { PhoneNeed(mac: id, project: nil, thread: $0) }
    }

    public var troubleText: PhoneTroubleText? {
        trouble.map { PhoneTroubleText($0, name: name, isAdded: isAdded, hint: isOffline ? .offline : hint) }
    }

    // MARK: Connecting

    /// The app is on screen, or the person wants it now.
    public func wake() {
        isAwake = true
        attempt = 0
        if isOn { return check() }
        connect()
    }

    /// The app left the screen. A press that still has no answer is told so.
    public func sleep() {
        // That Mac's person may have said yes already, and the one here hasn't: it doesn't keep this phone.
        if meeting != nil, !isAdded { ask(.forgetMe) }
        isAwake = false
        retry?.cancel()
        retry = nil
        letGo()
        state = .off
        finishPresses()
    }

    private func connect() {
        guard pipe == nil, isAwake else { return }
        retry?.cancel()
        retry = nil
        generation += 1
        state = .connecting
        guard let identity = identity() else { return stop(.other("This iPhone\u{2019}s keychain couldn\u{2019}t be read. Unlock the phone and try again.")) }
        expected = 1
        if let direct = mac.direct {
            let host = mac.host.isEmpty ? nil : mac.host
            return open(world.direct(PhoneDirectPlace(route: direct, sign: meeting?.sign ?? RemoteDirect.sign(of: mac.host), host: host)), as: identity, sayNow: false)
        }
        guard let route = mac.route else { return stop(.other(nil)) }
        let key: Data
        if let setupKey, let newKey { key = triesNewKey ? newKey.secret : setupKey } else {
            switch world.keys.secret(mac.keyName) {
            case .success(let secret?): key = secret
            // This phone was restored from a backup, say: only a new code helps.
            case .success(nil): return stop(.keyRefused)
            case .failure: return stop(.other("This iPhone\u{2019}s keychain couldn\u{2019}t be read. Unlock the phone and try again."))
            }
        }
        open(world.pipe(PhoneRoute(route), key), as: identity, sayNow: true)
    }

    /// `sayNow`: over SSH what is said waits until it is open. On a direct line the first word depends on the line.
    private func open(_ pipe: any PhonePipe, as identity: RemoteIdentity, sayNow: Bool) {
        self.pipe = pipe
        if sayNow { greet(as: identity, on: nil) }
        let current = generation
        Task { [weak self] in
            for await event in pipe.events {
                guard let self, self.generation == current else { break }
                guard case .opened(let binding?) = event else { self.take(event); continue }
                if self.meeting != nil { (pipe as? PhoneDirectPipe)?.saysConnect() }
                self.greet(as: identity, on: binding)
            }
        }
        // `ssh` got in, and then nothing answers.
        after(25) { link in if link.state == .connecting { link.hint = nil; link.stop(.unreachable) } }
    }

    private func greet(as identity: RemoteIdentity, on binding: String?) {
        let handshake = RemoteDeviceHandshake(identity: identity, name: world.name, kind: .phone, knownHost: mac.host.isEmpty ? nil : mac.host, binding: binding)
        self.handshake = handshake
        pipe?.send(RemoteWire.line(handshake.hello))
    }

    private func identity() -> RemoteIdentity? {
        switch world.keys.secret(PhoneMac.identityKey) {
        case .success(let secret?): return RemoteIdentity(secret: secret)
        case .success(nil):
            let new = RemoteIdentity()
            return world.keys.save(new.secret, as: PhoneMac.identityKey) ? new : nil
        case .failure: return nil
        }
    }

    private func take(_ event: PhonePipeEvent) {
        switch event {
        case .opened: break
        case .more: heard += 1
        case .line(let line):
            heard += 1
            if isOn { hear(line) } else { greet(line) }
        case .ended(let why): ended(why)
        }
    }

    private func greet(_ line: Data) {
        // What a shell's start-up files print comes first: only a line of the handshake counts.
        guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line), let step = handshake?.receive(greeting) else { return }
        switch step {
        case .send(let answer):
            if case .challenge(_, let host, _, _, _) = greeting { (pipe as? PhoneDirectPipe)?.isProved(by: host) }
            pipe?.send(RemoteWire.line(answer))
        case .showCode(let code):
            state = .waiting(code: code)
            if meeting != nil { digits = code }
            // That Mac gives up asking long before.
            after(15 * 60) { $0.stop(.lost) }
        // It asks nobody about a device it doesn't know: this phone was taken off its list.
        case .refused(.notLooking) where isAdded: stop(.removed)
        case .refused(let why): stop(.init(why))
        case .otherHost(let name): stop(.otherMachine(name: name))
        case .welcome(let host, let hostName, _):
            attempt = 0
            mac.name = hostName
            state = .on
            if meeting != nil { meet(host) } else if !isAdded { register() }
            // Earlier entries that didn't come are only sent with all of it.
            for key in watching.keys { ask(.watch(chat: key, have: fetching.contains(key) ? nil : chats[key]?.mark, most: most[key])) }
            sendWaitingPresses()
            if digits == nil || isAdded { beat() }
        }
    }

    private func ended(_ why: PhoneSSHEnd) {
        // The setup link's key is taken out there as soon as the new one is in: its answer may have got lost.
        if !isAdded, isKeySent, why == .keyRefused, !triesNewKey {
            triesNewKey = true
            letGo()
            return connect()
        }
        let wasOn = isOn
        let trouble: RemoteTrouble = switch why {
        case .unreachable, .maybeRefused, .localNetworkOff: .unreachable
        case .refused: .remoteLoginOff
        case .hostKeyChanged: .hostKeyChanged
        case .keyRefused: .keyRefused
        case .exited(let code, let said): RemoteTrouble(exitCode: Int32(truncatingIfNeeded: code), errorText: said, wasConnected: wasOn)
        case .lost: .lost
        case .other(let why): why
        }
        hint = why == .maybeRefused ? .maybeLoginOff : why == .localNetworkOff ? .localNetworkOff : nil
        if meeting?.isLeaving == true { return comeBack() }
        stop(trouble)
    }

    /// Ends this try and says why; tries again later where that can help.
    private func stop(_ why: RemoteTrouble) {
        letGo()
        state = .trouble(why)
        guard isAwake, triesAgain(why) else { return finishPresses() }
        // At once the first time, then 2, 4, 8 … seconds, at most a minute: the person is looking.
        let wait = attempt == 0 ? 0.3 : min(60, pow(2, Double(min(attempt, 6))))
        attempt += 1
        let seconds = wait * world.second
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
        dropOldPresses()
    }

    private func triesAgain(_ why: RemoteTrouble) -> Bool {
        // The person is at the setup page and has a button.
        guard isAdded || isKeySent else { return false }
        return switch why {
        // On another network a stranger may have its address, and a Mac that was busy or closing is soon back.
        case .hostKeyChanged, .remoteLoginOff, .tryLater: mac.seen != nil
        default: why.triesAgain
        }
    }

    private func letGo() {
        generation += 1
        clock?.cancel()
        clock = nil
        pipe?.close()
        pipe = nil
        handshake = nil
        digits = nil
        saidYes = false
        guard isFresh else { return }
        isFresh = false
        mac.seen = Date()
        onKeep?()
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor (PhoneLink) -> Void) {
        clock?.cancel()
        let current = generation, seconds = seconds * world.second
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.generation == current else { return }
            body(self)
        }
    }

    /// Every half minute: a line that died without a word is noticed.
    private func beat() { after(30) { $0.knock(grace: 10) } }

    private func knock(grace: Double) {
        let before = heard
        ask(.ping)
        after(grace) { link in if link.heard == before { link.stop(.lost) } else { link.beat() } }
    }

    /// The app is back, or the phone is on another network: is the line still there?
    public func check() {
        guard isAwake else { return }
        if isOn { return knock(grace: 5) }
        guard case .trouble(let why) = state, triesAgain(why) else { return }
        attempt = 0
        connect()
    }

    // MARK: Being connected

    /// That Mac let this phone in.
    private func meet(_ host: String) {
        guard let meeting, !isAdded else { return }
        mac.host = host
        if meeting.known == host || saidYes { return keepMac() }
        // Its person was faster: the digits stay until the one here has compared them.
        guard digits == nil else {
            // They don't stay for good: a phone put away here must not say yes an hour later. Two Macs give each other as long.
            return after(300) { link in
                link.ask(.forgetMe)
                link.stop(.unanswered)
            }
        }
        // It knows this phone from before, but not the other way round. It could be any Mac, so both are asked.
        guard !meeting.askedAgain else { return stopSettingUp("Remove this iPhone there, then try again.") }
        self.meeting?.askedAgain = true
        self.meeting?.isLeaving = true
        ask(.askAgain)
        after(5) { $0.comeBack() }
    }

    private func comeBack() {
        meeting?.isLeaving = false
        letGo()
        connect()
    }

    /// The person here compared the digits. `code`: those that were on screen when they pressed.
    public func allow(_ code: String) {
        guard meeting != nil, !isAdded, digits == code, !saidYes else { return }
        saidYes = true
        if isOn { keepMac() }
    }

    /// No, Cancel, or the page was left.
    public func refuse() {
        guard meeting != nil, !isAdded else { return }
        sleep()
    }

    private func keepMac() {
        isAdded = true
        if isOn { beat() }
        meeting = nil
        onAdded?()
        if let offer { take(offer) }
        digits = nil
    }

    // MARK: Being set up

    private func register() {
        guard let newKey else { return }
        // It got in with the new key: that Mac has it.
        if triesNewKey { return keepKey() }
        // Asked before the connection dropped: that press is sent again by itself.
        guard !order.contains(where: { if case .register = presses[$0]?.request { true } else { false } }) else { return }
        isKeySent = true
        press({ .register(id: $0, key: newKey.publicLine) }) { [weak self] problem in
            guard let self, !self.isAdded else { return }
            guard let problem else { return self.keepKey() }
            // No answer: the next connection finds out.
            if self.isOn { self.stopSettingUp(problem) }
        }
    }

    private func keepKey() {
        guard let newKey, !isAdded else { return }
        guard world.keys.save(newKey.secret, as: mac.keyName) else {
            return stopSettingUp("This iPhone\u{2019}s keychain couldn\u{2019}t be written to. Unlock the phone and scan a new code.")
        }
        setupKey = nil
        isAdded = true
        drop { if case .register = $0 { true } else { false } }
        onAdded?()
        if let offer { take(offer) }
    }

    private func stopSettingUp(_ problem: String) {
        isKeySent = false
        letGo()
        state = .trouble(.other(problem))
    }

    // MARK: What that Mac says

    private func hear(_ line: Data) {
        guard let numbered = RemoteWire.read(RemoteNumbered.self, from: line) else { return }
        // None can go missing over one connection; if one did, everything on screen is asked for again.
        if numbered.n != expected { for key in watching.keys { ask(.watch(chat: key, have: nil, most: most[key])) } }
        expected = numbered.n + 1
        guard let event = numbered.event else { return }
        switch event {
        case .projects(let new):
            var projects = new.projects
            for index in projects.indices where projects[index].icon == nil { projects[index].icon = project(projects[index].id)?.icon }
            mac.projects = projects
            // The first list of a connection is whole: an older Aere there says none.
            mac.chats = new.chats(after: isFresh ? mac.chats : nil)
            startedChatsAreThere()
            agents = new.agents
            looksForAgents = new.looksForAgents ?? false
            if let addresses = new.addresses { mac.take(addresses: addresses) }
            if let about = new.about, mac.direct != nil {
                mac.kind = RemoteMachineKind(said: about.kind).rawValue
                if let route = about.route?.cleaned { mac.direct = route.keepingTailscale(of: mac.direct) }
            }
            mac.seen = Date()
            isFresh = true
            onKeep?()
        case .chat(let chat):
            guard watching[chat.id] != nil else { return }
            gone.remove(chat.id)
            fetching.remove(chat.id)
            chats[chat.id] = chat
            tidy(after: chat)
        case .changed(let change):
            guard watching[change.chat] != nil else { return }
            guard var chat = chats[change.chat], chat.apply(change) else {
                return ask(.watch(chat: change.chat, have: nil, most: most[change.chat]))
            }
            chats[change.chat] = chat
            tidy(after: chat)
        case .gone(let key):
            chats[key] = nil
            // Opened here before that Mac has started it: it comes by itself then.
            guard !outgoing.contains(where: { $0.startsChat == true && $0.chat == key }), unstarted[key.uuidString] == nil else { return }
            gone.insert(key)
        case .done(let id, let problem): finish(id, problem)
        case .alerts(let offer): take(offer)
        // For Macs only.
        case .folders, .port, .browse, .stopBrowsing, .browsingDone, .browsingOpen, .pong: break
        case .ended(let why): if meeting?.isLeaving == true { comeBack() } else { stop(.init(why)) }
        }
    }

    private func ask(_ request: RemoteRequest) { if isOn { pipe?.send(RemoteWire.line(request)) } }

    // MARK: Chats on screen

    /// Every `watch` has its `unwatch`: a thread and its question are two pages of the same chat.
    public func watch(_ chat: UUID) {
        watching[chat, default: 0] += 1
        guard watching[chat] == 1 else { return }
        most[chat] = Self.firstEntries
        ask(.watch(chat: chat, have: nil, most: Self.firstEntries))
    }

    public func unwatch(_ chat: UUID) {
        guard let count = watching[chat] else { return }
        if count > 1 { watching[chat] = count - 1; return }
        watching[chat] = nil
        most[chat] = nil
        fetching.remove(chat)
        chats[chat] = nil
        gone.remove(chat)
        ask(.unwatch(chat: chat))
    }

    /// Earlier entries, as far as that Mac has them.
    public func showMore(_ chat: UUID) {
        guard isOn, let now = most[chat], (chats[chat]?.hidden ?? 0) > 0 else { return }
        most[chat] = max(now, chats[chat]?.entries.count ?? 0) + Self.firstEntries * 2
        fetching.insert(chat)
        ask(.watch(chat: chat, have: nil, most: most[chat]))
    }
    public func isFetching(_ chat: UUID) -> Bool { fetching.contains(chat) }

    /// The person looked at what it did last.
    public func saySeen(_ chat: UUID) { if chats[chat]?.state.isUnseen == true { ask(.seen(chat: chat)) } }

    // MARK: Alerts

    private func take(_ offer: RemoteAlertOffer) {
        self.offer = offer
        // While it is being set up nothing of it is kept (`keepKey`).
        guard isAdded else { return }
        let key = offer.isPossible ? offer.key : nil
        // That Mac still sends them from before this phone was set up anew. Here nothing listens for them any more, so they are off.
        if let key, key.name != mac.alertKey, !wantsAlerts {
            forgetAlerts()
            press({ .alerts(id: $0, on: false, account: nil) }) { _ in }
            return
        }
        if let key, !world.alertKeys.save(key.secret, as: key.name) { return }
        guard key?.name != mac.alertKey else { return }
        forgetAlerts()
        mac.alertKey = key?.name
        onKeep?()
    }

    func forgetAlerts() {
        if let old = mac.alertKey { world.alertKeys.remove(old) }
        mac.alertKey = nil
    }

    /// `account`: whose iCloud this phone uses (`RemoteAlertAccount.word`). Returns why not, in words.
    public func setAlerts(_ on: Bool, account: String?) async -> String? {
        wantsAlerts = on
        defer { wantsAlerts = false }
        return await press { .alerts(id: $0, on: on, account: account) }
    }
    /// One alert in a few seconds.
    public func tryAlert() async -> String? { await press { .tryAlert(id: $0) } }

    // MARK: Presses

    /// Sends what the person did. Returns the problem in plain words; nil: that Mac did it.
    public func press(_ make: (_ id: String) -> RemoteRequest) async -> String? {
        await withCheckedContinuation { continuation in press(make) { continuation.resume(returning: $0) } }
    }

    private func press(_ make: (_ id: String) -> RemoteRequest, done: @escaping (String?) -> Void) {
        let id = UUID().uuidString
        let request = make(id)
        guard isOn || state == .connecting || retry != nil else { return done(unsent) }
        presses[id] = Press(request: request, at: Date(), wasSent: isOn, done: done)
        order.append(id)
        ask(request)
    }

    private var unsent: String { "It wasn\u{2019}t sent: \(name) can\u{2019}t be reached now." }
    private var unsure: String { "The connection dropped, so it may not have arrived. Look at the chat before you try again." }
    public var hasPresses: Bool { !order.isEmpty }

    private func finish(_ id: String, _ problem: String?) {
        order.removeAll { $0 == id }
        presses.removeValue(forKey: id)?.done(problem)
    }

    private func finishPresses() { for id in order { finish(id, presses[id]?.wasSent == true ? unsure : unsent) } }

    private func drop(where isOne: (RemoteRequest) -> Bool) {
        for id in order where presses[id].map({ isOne($0.request) }) ?? true { finish(id, nil) }
    }

    private func sendWaitingPresses() {
        dropOldPresses()
        for id in order {
            guard let request = presses[id]?.request else { continue }
            presses[id]?.wasSent = true
            ask(request)
        }
    }

    private func dropOldPresses() {
        let lifetime = Self.pressLifetime * world.second
        for id in order where presses[id].map({ Date().timeIntervalSince($0.at) >= lifetime }) ?? true {
            finish(id, presses[id]?.wasSent == true ? unsure : unsent)
        }
    }

    // MARK: Messages

    public func send(_ text: String, project: UUID, chat: UUID?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        send(Outgoing(id: UUID(), project: project, chat: chat, text: text))
    }
    /// `PhoneMac.unstarted`.
    private var unstarted: [String: String] { didSet { onKeep?() } }

    /// Starts a chat outside projects with its first message, which mustn't be empty. Returns the id it has from now on, here and there, so
    /// that its page can be opened at once. `agent`: one of `agents`; nil: that Mac picks.
    @discardableResult
    public func startChat(agent: String?, text: String) -> UUID {
        let chat = UUID()
        send(Outgoing(id: UUID(), project: RemoteWire.noProject, chat: chat, text: text.trimmingCharacters(in: .whitespacesAndNewlines), startsChat: true, agent: agent))
        return chat
    }

    private func send(_ new: Outgoing) {
        var message = new
        if new.project == RemoteWire.noProject, let chat = new.chat {
            let earlier = outgoing.first { $0.startsChat == true && $0.chat == chat }, changed = unstarted.removeValue(forKey: chat.uuidString)
            let isThere = mac.chats?.contains { $0.id == chat } == true
            // The chat's first message didn't get there: this one starts it.
            if isThere || (earlier != nil && earlier?.problem == nil) {
                (message.startsChat, message.agent) = (nil, nil)
            } else if let agent = changed ?? earlier.map({ $0.agent ?? "" }) {
                (message.startsChat, message.agent, message.isChanged) = (true, agent.isEmpty ? nil : agent, true)
            }
        }
        send(as: message)
    }

    /// The Mac has the chats that were started here: their first messages did arrive, whatever became of the answer.
    private func startedChatsAreThere() {
        for message in outgoing where message.startsChat == true && message.problem != nil && mac.chats?.contains(where: { $0.id == message.chat }) == true {
            if message.isChanged != true { discard(message.id) }
            else if let index = outgoing.firstIndex(where: { $0.id == message.id }) { (outgoing[index].startsChat, outgoing[index].agent) = (nil, nil) }
        }
        for key in unstarted.keys where mac.chats?.contains(where: { $0.id.uuidString == key }) == true { unstarted[key] = nil }
    }

    private func send(as message: Outgoing) {
        outgoing.append(message)
        guard message.text.count <= RemoteWire.maxMessageCharacters else { return note("It\u{2019}s too long for one message.", for: message.id) }
        press({ id in
            if message.startsChat == true, let chat = message.chat { return .newChat(id: id, chat: chat, folder: nil, agent: message.agent, text: message.text) }
            return .send(id: id, project: message.project, chat: message.chat, text: message.text)
        }) { [weak self] problem in
            if let problem { self?.note(problem, for: message.id) } else { self?.arrived(message.id) }
        }
    }

    /// It stays until the chat shows it, so that it doesn't go and come back.
    private func arrived(_ message: UUID) {
        guard let index = outgoing.firstIndex(where: { $0.id == message }) else { return }
        outgoing[index].isThere = true
        let seconds = 2 * world.second
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.discard(message)
        }
    }

    /// `chat` came or changed: what it shows now isn't on its way any more, and an answer to an earlier question is over.
    private func tidy(after chat: RemoteChat) {
        if let kept = answers[chat.id] {
            if let ask = chat.state.ask { answers[chat.id]?[Self.place(of: ask).form]?.asked = Date() }
            for (form, one) in kept where Date().timeIntervalSince(one.asked) > 5 * 60 { answers[chat.id]?[form] = nil }
        }
        guard outgoing.contains(where: \.isThere) else { return }
        let shown = chat.state.waiting + chat.entries.suffix(6).filter { $0.kind == "user" }.map(\.text)
        outgoing.removeAll { $0.isThere && $0.project == chat.project && belongs($0, to: chat.id) && shown.contains($0.text) }
    }

    public func sendAgain(_ message: UUID) {
        guard let old = outgoing.first(where: { $0.id == message }), old.problem != nil else { return }
        outgoing.removeAll { $0.id == message }
        send(Outgoing(id: UUID(), project: old.project, chat: old.chat, text: old.text, startsChat: old.startsChat, agent: old.agent, isChanged: old.isChanged))
    }

    /// Back in the box, to be changed: for one that is too long, or that was meant for something else.
    public func edit(_ message: UUID) {
        guard let old = outgoing.first(where: { $0.id == message }), old.problem != nil else { return }
        let written = draft(project: old.project, chat: old.chat)
        setDraft(written.isEmpty ? old.text : old.text + "\n\n" + written, project: old.project, chat: old.chat)
        if let chat = old.chat, old.startsChat == true { unstarted[chat.uuidString] = old.agent ?? "" }
        outgoing.removeAll { $0.id == message }
    }

    public func discard(_ message: UUID) {
        guard let old = outgoing.first(where: { $0.id == message }) else { return }
        outgoing.removeAll { $0.id == message }
        // One written after it starts the chat then.
        if old.startsChat == true, old.problem != nil, mac.chats?.contains(where: { $0.id == old.chat }) != true,
           let next = outgoing.firstIndex(where: { $0.chat == old.chat && $0.problem != nil }) {
            (outgoing[next].startsChat, outgoing[next].agent, outgoing[next].isChanged) = (true, old.agent, true)
        }
    }

    /// Those that didn't arrive.
    public var undelivered: [Outgoing] { outgoing.filter { $0.problem != nil } }

    private func note(_ problem: String, for message: UUID) {
        if let index = outgoing.firstIndex(where: { $0.id == message }) { outgoing[index].problem = problem }
    }

    public func outgoing(project: UUID, chat: UUID?) -> [Outgoing] {
        outgoing.filter { message in message.project == project && (chat.map { belongs(message, to: $0) } ?? (message.chat == nil)) }
    }

    /// One to a project that had no coordinator yet went to the one it has now.
    private func belongs(_ message: Outgoing, to chat: UUID) -> Bool {
        message.chat == chat || (message.chat == nil && self.project(message.project)?.coordinator?.id == chat)
    }

    // MARK: Writing

    /// A project's coordinator has the project's: it is there before its chat is.
    private func draftKey(_ project: UUID, _ chat: UUID?) -> String {
        (chat.flatMap { $0 == self.project(project)?.coordinator?.id ? nil : $0 } ?? project).uuidString
    }
    public func draft(project: UUID, chat: UUID?) -> String { drafts[draftKey(project, chat)] ?? "" }
    public func setDraft(_ text: String, project: UUID, chat: UUID?) {
        let key = draftKey(project, chat), text = text.isEmpty ? nil : text
        if drafts[key] != text { drafts[key] = text }
    }

    public func answer(to ask: RemoteAsk, in chat: UUID) -> Answer? {
        let place = Self.place(of: ask)
        return answers[chat]?[place.form]?.each[place.index]
    }
    /// Nil once it was given: from then on the Mac says what the answer is. What must not be shown again isn't kept, as on the Mac.
    public func setAnswer(_ answer: Answer?, to ask: RemoteAsk, in chat: UUID) {
        let place = Self.place(of: ask)
        answers[chat, default: [:]][place.form, default: Answers()].each[place.index] = ask.question?.hidesAnswer == true ? nil : answer
    }

    /// A question of a form gets a new id each time it is asked.
    private static func place(of ask: RemoteAsk) -> (form: String, index: Int) { (ask.form ?? ask.id, ask.form == nil ? 0 : ask.question?.position?.index ?? 0) }
}
