//
//  RemoteDirectCenter.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) The direct connections of this Mac (docs/features/your-machines.md, "The direct connection"):
//  it listens while there is a reason to, answers who it is, hands what the other Mac asks to `RemoteHost`, and gives
//  `RemoteMachineLink` a line to a Mac, one that is there already if it has room.
//
//  It listens only while the Your Machines page is open, or once a Mac was connected this way. A stranger gets a line with
//  nothing on it: no name, nobody is asked, closed after 20 seconds.
//

import AereAgentKit
import AppKit
import Network

@MainActor
final class RemoteDirectCenter {
    static let shared = RemoteDirectCenter()
    /// `isLooking` changed, or whether this Mac can be found.
    static let didChange = Notification.Name("aere.remoteDirectCenter.didChange")
    /// How many who haven't said who they are may be on a line at once. For one more another goes, first the one that has kept silent
    /// longest: whoever only opens lines doesn't keep a Mac out that is known here.
    static let maxStrangers = 32
    /// What one of them may ask on its line, handshakes and words: Aere needs three. Each costs this Mac a signature.
    static let maxStrangerAsks = 8
    static var strangerTime: TimeInterval = 20
    /// A line nobody uses is kept this long: the next use may follow at once.
    static var idleTime: TimeInterval = 20

    private(set) var lines: [RemoteDirectLine] = []
    /// What the other Mac asks of this one, by line.
    private var hosts: [ObjectIdentifier: RemoteHostConnection] = [:]
    private var listener: NWListener?
    /// The port this Mac is reached on now. Nil: it isn't listening.
    private(set) var port: UInt16?
    private var portsLeft: [UInt16] = []
    private var tryAgain: DispatchWorkItem?
    /// Your Machines pages on screen.
    private var looking = 0
    private var tailscaleNames: [String] = []
    /// What the listener's Bonjour record says.
    private var said: [String: String]?
    /// (Tests) They listen on no port.
    static var portOverride: UInt16?

    private init() {
        // `RemoteMachines` sees to it once there is a machine in its list; this is for the first one, while it is being connected.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if RemoteMachines.shared.list.isEmpty { RemoteDirectCenter.shared.closeAll() } }
        }
    }

    /// The person has the page open, so another Mac may ask to be connected.
    var isLooking: Bool { looking > 0 }

    func startLooking() {
        looking += 1
        guard looking == 1 else { return }
        follow()
        changed()
    }

    func stopLooking() {
        guard looking > 0 else { return }
        looking -= 1
        guard looking == 0 else { return }
        follow()
        // A question that was on the page.
        RemoteHost.shared.windowsChanged()
        changed()
    }

    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    // MARK: Being found

    private var isWanted: Bool {
        guard AereSettings.shared.agentsEnabled else { return false }
        return isLooking || RemoteHost.shared.isSharing && RemoteHost.shared.devices.contains { $0.isDirect == true }
    }

    /// Tests listen on no port and look at no real network: macOS would ask the person at that Mac about it, for each new build.
    /// `--no-local-network` (Dev builds only): so for a play-test on a Mac somebody uses (`tools/playtest/pt`).
    static let mayUseTheNetwork = !(AereBuildIdentity.isTestProcess || AereLaunchOptions.current.isUITesting
        || AereBuildIdentity.current.isDev && ProcessInfo.processInfo.arguments.contains("--no-local-network"))

    /// Called at launch, and whenever the page, the devices or the agents switch changed.
    func follow() {
        RemoteHost.shared.forgetUnconfirmed()
        guard isWanted, Self.mayUseTheNetwork else {
            tryAgain?.cancel()
            tryAgain = nil
            guard listener != nil else { return }
            stopListening()
            // Those that are connected stay: they are let go when they are removed or switched off.
            return changed()
        }
        if listener == nil { portsLeft = Array(RemoteDirect.ports); listen() } else { sayWhoThisIs() }
        lookUpTailscale()
    }

    private func stopListening() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        port = nil
        said = nil
    }

    private func listen() {
        guard let number = portsLeft.first, let port = NWEndpoint.Port(rawValue: number) else {
            // All taken, or no network at all: again in a while.
            tryAgain?.cancel()
            let work = DispatchWorkItem { MainActor.assumeIsolated { RemoteDirectCenter.shared.follow() } }
            tryAgain = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
            return
        }
        portsLeft.removeFirst()
        guard let made = Self.listener(RemoteTCP.parameters, on: port) else { return listen() }
        listener = made
        made.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
        made.stateUpdateHandler = { [weak self, weak made] state in
            MainActor.assumeIsolated {
                guard let self, let made, self.listener === made else { return }
                switch state {
                case .ready:
                    self.port = number
                    self.sayWhoThisIs()
                    self.changed()
                case .failed:
                    self.stopListening()
                    self.listen()
                default: break
                }
            }
        }
        sayWhoThisIs()
        made.start(queue: .main)
    }

    /// No `newConnectionLimit`: that is how many connections it takes in all, not at once, and then it is deaf. `take` sees to how many there are.
    nonisolated static func listener(_ parameters: NWParameters, on port: NWEndpoint.Port) -> NWListener? { try? NWListener(using: parameters, on: port) }

    /// The Bonjour record: a mark of this Mac's key, and only while the page is open its name and where it is on Tailscale. Called whenever
    /// one of these may have changed.
    func sayWhoThisIs() {
        Task { @MainActor [weak self] in
            guard let identity = await RemoteMac.identity(), let self, let listener = self.listener else { return }
            let me = self.nearby(identity), record = self.isLooking ? RemoteDirect.record(of: me) : [:]
            guard record != self.said else { return }
            self.said = record
            listener.service = NWListener.Service(name: me.sign, type: RemoteDirect.service, domain: nil, txtRecord: NWTXTRecord(record))
        }
    }

    private func nearby(_ identity: RemoteIdentity) -> RemoteNearby {
        RemoteNearby(name: RemoteMac.name, kind: RemoteMac.kind.rawValue, sign: RemoteDirect.sign(of: identity.id), addresses: RemoteMac.tailscaleAddresses, port: port)
    }

    private func lookUpTailscale() {
        Task { @MainActor [weak self] in
            let names: [String] = if case .on(let names) = await RemoteChecks.tailscale() { names } else { [] }
            self?.tailscaleNames = names
        }
    }

    /// Where the other Mac finds this one from now on.
    var about: RemoteAbout {
        var addresses = RemoteMac.localAddresses()
        // The names come from Tailscale's command, which not every Mac has and which was asked a while ago; the numbers say whether it is on.
        let numbers = RemoteMac.tailscaleAddresses
        for one in (numbers.isEmpty ? [] : tailscaleNames) + numbers where !addresses.contains(one) { addresses.append(one) }
        return RemoteAbout(kind: RemoteMac.kind, route: (Self.portOverride ?? port).map { RemoteDirectRoute(addresses: Array(addresses.prefix(RemoteDirect.maxAddresses)), port: $0) })
    }

    /// For the code on the page, which a phone scans that can't see this Mac on its network. Nil: this Mac can't be reached now.
    func invite() async -> RemoteDirectInvite? {
        // Its own name on the network is always there, and leads nowhere without one.
        guard let identity = await RemoteMac.identity(), let route = about.route, route.addresses.contains(where: { !$0.hasSuffix(".local") }) else { return nil }
        return RemoteDirectInvite(name: RemoteMac.name, kind: RemoteMac.kind, sign: RemoteDirect.sign(of: identity.id), route: route)
    }

    // MARK: Lines

    private func accept(_ connection: NWConnection) {
        // Only from another machine: a program here, a chat's agent say, has no business on this line.
        if case .hostPort(let host, _) = connection.endpoint, RemoteMac.isOwn(host) { return connection.cancel() }
        connection.start(queue: .main)
        let socket = RemoteTCP(connection)
        let line = take(socket)
        line.start()
        socket.begin()
    }

    /// A line that came in. (Tests give their own socket.)
    func take(_ socket: any RemoteDirectSocket) -> RemoteDirectLine {
        let strangers = lines.filter { isStranger($0) && !isAskedAbout($0) }
        if strangers.count >= Self.maxStrangers, let one = strangers.first(where: { $0.asks == 0 }) ?? strangers.first { drop(one) }
        let line = RemoteDirectLine(.listens, socket: socket)
        keep(line)
        // Whoever doesn't say who they are doesn't hold a place, unless the person is being asked about them.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.strangerTime) { [weak self, weak line] in
            MainActor.assumeIsolated {
                guard let self, let line, self.isStranger(line), !self.isAskedAbout(line) else { return }
                self.drop(line)
            }
        }
        return line
    }

    /// Who came in without saying who they are.
    private func isStranger(_ line: RemoteDirectLine) -> Bool { line.side == .listens && line.peer == nil }
    /// The person is looking at its number.
    private func isAskedAbout(_ line: RemoteDirectLine) -> Bool {
        hosts[ObjectIdentifier(line)].map { RemoteHost.shared.asking?.connection === $0 } ?? false
    }

    /// False: somebody unknown asked too much. One who came in is gone; on a line this Mac made it hears nothing more.
    private func mayAsk(_ line: RemoteDirectLine) -> Bool {
        guard line.peer == nil else { return true }
        line.asks += 1
        guard line.asks > Self.maxStrangerAsks else { return true }
        if isStranger(line) { drop(line) } else { line.endAnswering() }
        return false
    }

    private func keep(_ line: RemoteDirectLine) {
        lines.append(line)
        line.onWord = { [weak self, weak line] word in if let line { self?.hear(word, on: line) } }
        line.onTheirs = { [weak self, weak line] said in if let line { self?.hear(said, on: line) } }
        line.onEnd = { [weak self, weak line] _ in if let line { self?.forget(line) } }
    }

    private func hear(_ word: RemoteDirectWord, on line: RemoteDirectLine) {
        guard mayAsk(line) else { return }
        // Now, not later: the handshake is right behind it.
        if word == .connects { line.isToConnect = true; return }
        Task { @MainActor [weak self, weak line] in
            guard let identity = await RemoteMac.identity(), let self, let line else { return }
            switch word {
            case .whoAreYou: line.say(.me(self.isLooking ? self.nearby(identity) : nil))
            case .areYou(let sign): line.say(.itsMe(proof: sign == RemoteDirect.sign(of: identity.id) ? line.binding.map(identity.presence) : nil))
            case .me, .itsMe, .connects: break
            }
        }
    }

    private func hear(_ said: RemoteDirectLine.Said, on line: RemoteDirectLine) {
        let key = ObjectIdentifier(line)
        switch said {
        case .line(let data):
            if hosts[key] == nil {
                guard mayAsk(line) else { return }
                guard let opened = RemoteHost.shared.open(on: line, close: { [weak self, weak line] in if let line { self?.answered(line) } }) else { return line.endAnswering() }
                hosts[key] = opened
            }
            hosts[key]?.receive(data)
        case .end:
            let host = hosts.removeValue(forKey: key)
            host?.closed()
            letGoIfIdle(line)
        }
    }

    /// This Mac ended what the other one asked of it.
    private func answered(_ line: RemoteDirectLine) {
        let host = hosts.removeValue(forKey: ObjectIdentifier(line))
        line.endAnswering()
        host?.closed()
        letGoIfIdle(line)
    }

    /// The other Mac was let in, or let this one in: who it is is known now, and it may be used the other way too.
    func isKnown(_ line: RemoteDirectLine, as peer: String) {
        guard line.peer != peer else { return }
        line.peer = peer
        // This Mac may have been waiting for a way to that one.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // While it is being connected it isn't sure yet that it knows this one (`RemoteMachines.isMutual` comes back to it).
                guard RemoteHost.shared.unconfirmed?.device != peer else { return }
                RemoteMachines.shared.isThere(peer)
            }
        }
    }

    /// A line to that Mac this Mac isn't using yet.
    func free(to peer: String?) -> RemoteDirectLine? {
        guard let peer else { return nil }
        return lines.first { $0.peer == peer && $0.isOpen && !$0.isUsed }
    }

    /// One the dialer made.
    func adopt(_ line: RemoteDirectLine) {
        guard line.isOpen, !lines.contains(where: { $0 === line }) else { return }
        keep(line)
    }

    /// What somebody unknown has begun on it keeps it only while the person is asked about them.
    private func isIdle(_ line: RemoteDirectLine) -> Bool { line.peer == nil && !isAskedAbout(line) ? !line.isUsed : !line.isInUse }

    func letGoIfIdle(_ line: RemoteDirectLine) {
        guard isIdle(line) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTime) { [weak self, weak line] in
            MainActor.assumeIsolated {
                guard let self, let line, self.isIdle(line) else { return }
                self.drop(line)
            }
        }
    }

    /// Nothing comes from there any more, though nobody said so: no use of it goes on, and none begins.
    func isDead(_ line: RemoteDirectLine) { drop(line) }

    private func drop(_ line: RemoteDirectLine) {
        guard lines.contains(where: { $0 === line }) else { return }
        line.close()
        forget(line)
    }

    private func forget(_ line: RemoteDirectLine) {
        lines.removeAll { $0 === line }
        hosts.removeValue(forKey: ObjectIdentifier(line))?.closed()
    }

    /// The Mac goes to sleep, or Aere quits: the others needn't find out by themselves.
    func closeAll() {
        RemotePairing.shared.lineIsGone()
        RemoteHost.shared.cancelUnconfirmed()
        for line in lines { drop(line) }
    }

    func resetForTests() {
        for line in lines { drop(line) }
        lines = []
        hosts = [:]
        looking = 0
        tryAgain?.cancel()
        tryAgain = nil
        stopListening()
        tailscaleNames = []
        Self.portOverride = nil
        Self.strangerTime = 20
        Self.idleTime = 20
        RemoteDialer.override = nil
        RemoteDialer.seconds = 10
    }
}

/// The way to a Mac over a direct line, for `RemoteMachineLink`: what `ssh` is to the others.
@MainActor
final class RemoteDirectPipe: RemotePipe {
    var onLine: ((Data) -> Void)?
    /// `ssh` only.
    var onErrorText: ((String) -> Void)?
    var onEnd: ((Int32, String) -> Void)?
    /// The line is there: a handshake on it has to name it (`RemoteSecureLine.binding`).
    var onOpen: ((_ binding: String) -> Void)?
    /// Instead of `onEnd`: why there is no line, or that it is over.
    var onTrouble: ((RemoteTrouble) -> Void)?

    private let route: RemoteDirectRoute
    private let host: String?
    private let sign: String?
    private let place: NWEndpoint?
    private(set) var line: RemoteDirectLine?
    private var dialing: Task<Void, Never>?
    private var isOver = false

    /// `host`: the key of the Mac it has to be, once known; `sign`: its short mark, which is known before. `place`: where Bonjour saw it.
    init(route: RemoteDirectRoute, host: String?, sign: String?, place: NWEndpoint? = nil) {
        self.route = route
        self.host = host
        self.sign = sign ?? host.map(RemoteDirect.sign)
        self.place = place
    }

    func start() {
        if let line = RemoteDirectCenter.shared.free(to: host) { return use(line) }
        dialing = Task { @MainActor [weak self, route, sign, host, place] in
            let result = await RemoteDialer.line(to: route, sign: sign, host: host, bonjour: place)
            guard let self, !self.isOver else {
                if case .success(let line) = result { line.close() }
                return
            }
            switch result {
            case .failure(let why):
                // That Mac may have come here meanwhile.
                if let line = RemoteDirectCenter.shared.free(to: self.host) { return self.use(line) }
                self.end(why)
            case .success(let line):
                RemoteDirectCenter.shared.adopt(line)
                self.use(line)
            }
        }
    }

    private func use(_ line: RemoteDirectLine) {
        let isUsed = line.use { [weak self] said in
            guard let self, !self.isOver else { return }
            switch said {
            case .line(let data): self.onLine?(data)
            case .end: self.end(.lost)
            }
        }
        guard isUsed, let binding = line.binding else { return end(.lost) }
        self.line = line
        onOpen?(binding)
    }

    func send(_ data: Data) { line?.ask(data) }

    func close() {
        guard !isOver else { return }
        isOver = true
        dialing?.cancel()
        guard let line else { return }
        line.endUse()
        RemoteDirectCenter.shared.letGoIfIdle(line)
    }

    private func end(_ why: RemoteTrouble) {
        guard !isOver else { return }
        isOver = true
        if let line { RemoteDirectCenter.shared.letGoIfIdle(line) }
        onTrouble?(why)
    }
}
