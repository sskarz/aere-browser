//
//  RemoteDirectCenter.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) The direct connections of this Mac (docs/features/your-machines.md, "The direct connection"):
//  it listens while there is a reason to, answers who it is, hands what the other Mac asks to `RemoteHost`, and gives
//  `RemoteMachineLink` a line to a Mac, one that is there already if it has room.
//
//  It listens to the whole network only while the Your Machines page is open, or once a Mac was connected this way. A stranger gets a line
//  with nothing on it: no name, nobody is asked, closed after 20 seconds. Otherwise it listens at this Mac's Tailscale number alone, and
//  only the person's own machines get a line there: so Connect on one of them raises the question here without the page.
//

import AereAgentKit
import AppKit
import Network
import SystemConfiguration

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
    /// Who can reach the listener.
    private enum Place: Equatable {
        case everywhere
        /// This Mac's number there.
        case tailscale(String)
    }
    private var place: Place?
    /// The old listener is on its way out, and the new one wants its port.
    private var isMoving = false
    private var moves = 0
    /// The port this Mac is reached on now. Nil: it isn't listening.
    private(set) var port: UInt16?
    private var portsLeft: [UInt16] = []
    private var tryAgain: DispatchWorkItem?
    private var retries = 0
    /// Your Machines pages on screen.
    private var looking = 0
    private var tailscaleNames: [String] = []
    /// What the listener's Bonjour record says.
    private var said: [String: String]?
    /// Bonjour said no, so many times in a row. Until `sayAgain` this Mac listens without it.
    private var refusals = 0
    private var sayAgain: DispatchWorkItem?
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
        refusals = 0
        sayAgain?.cancel()
        sayAgain = nil
        RemoteHost.shared.pageOpened()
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

    /// Where this Mac should listen now.
    private var wanted: Place? {
        guard AereSettings.shared.agentsEnabled, Self.mayUseTheNetwork else { return nil }
        if isLooking || RemoteHost.shared.isSharing && RemoteHost.shared.devices.contains(where: { $0.isDirect == true }) { return .everywhere }
        return answersOwnMachines ? RemoteMac.tailscaleAddresses.first.map(Place.tailscale) : nil
    }

    /// Whether the person's own machines on Tailscale get an answer while the page is closed. The one place that decides it.
    private var answersOwnMachines: Bool { Self.mayWaitOnTailscale }
    var answersWithoutThePage: Bool { answersOwnMachines && !RemoteMac.tailscaleAddresses.isEmpty }

    /// Not a Dev build beside the person's own Aere, unless it is told to: their other Macs would find the wrong one.
    private static let mayWaitOnTailscale = !AereBuildIdentity.current.isDev || ProcessInfo.processInfo.arguments.contains("--waits-on-tailscale")

    /// Tests listen on no port and look at no real network: macOS would ask the person at that Mac about it, for each new build.
    /// `--no-local-network` (Dev builds only): so for a play-test on a Mac somebody uses (`tools/playtest/pt`).
    static let mayUseTheNetwork = !(AereBuildIdentity.isTestProcess || AereLaunchOptions.current.isUITesting
        || AereBuildIdentity.current.isDev && ProcessInfo.processInfo.arguments.contains("--no-local-network"))

    /// Called at launch, and whenever the page, the devices, the agents switch or Tailscale changed.
    func follow() {
        RemoteHost.shared.forgetUnconfirmed()
        watchTunnels(AereSettings.shared.agentsEnabled && Self.mayUseTheNetwork && answersOwnMachines)
        guard !isMoving else { return }
        guard let wanted else {
            tryAgain?.cancel()
            tryAgain = nil
            port = nil
            guard listener != nil else { return }
            stopListening()
            // Those that are connected stay: they are let go when they are removed or switched off.
            return changed()
        }
        if listener == nil {
            place = wanted
            portsLeft = Array(RemoteDirect.ports)
            listen()
        } else if place == wanted {
            sayWhoThisIs()
        } else {
            return move()
        }
        // Its names are for a Mac that gets connected (`about`): just waiting for one starts no program.
        if wanted == .everywhere { lookUpTailscale() }
    }

    private func stopListening() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        port = nil
        said = nil
    }

    /// Listens in the other place, on the same port if it can: it is free once the old listener is gone.
    private func move() {
        guard let old = listener else { return }
        let before = port
        isMoving = true
        moves += 1
        let move = moves
        stopListening()
        // What is said of this Mac meanwhile (`about`).
        port = before
        old.stateUpdateHandler = { state in
            guard case .cancelled = state else { return }
            MainActor.assumeIsolated { RemoteDirectCenter.shared.hasMoved(move) }
        }
        // It always says so. If it ever didn't, this Mac would be deaf until Aere is opened again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { RemoteDirectCenter.shared.hasMoved(move) } }
    }

    private func hasMoved(_ move: Int) {
        guard isMoving, move == moves else { return }
        isMoving = false
        follow()
    }

    /// The system tells when a tunnel gets or loses its address: Tailscale came on, or went.
    private var tunnels: SCDynamicStore?

    private func watchTunnels(_ on: Bool) {
        guard on != (tunnels != nil) else { return }
        guard on else {
            tunnels.map { _ = SCDynamicStoreSetDispatchQueue($0, nil) }
            tunnels = nil
            return
        }
        guard let store = SCDynamicStoreCreate(nil, "Aere" as CFString, { _, _, _ in MainActor.assumeIsolated { RemoteDirectCenter.shared.tunnelsChanged() } }, nil) else { return }
        SCDynamicStoreSetNotificationKeys(store, nil, ["State:/Network/Interface/utun[0-9]+/IPv4"] as CFArray)
        SCDynamicStoreSetDispatchQueue(store, .main)
        tunnels = store
    }

    private func tunnelsChanged() {
        // Also what is being asked just now: it may be about the network from before.
        ownMachines = nil
        askingTailscale = nil
        retries = 0
        follow()
    }

    private func listen() {
        guard let number = portsLeft.first, let port = NWEndpoint.Port(rawValue: number) else {
            // All taken, or no network at all: again in a while. While it only waits on Tailscale three times at most, then when something
            // changes: a Mac that nobody connects to has nothing on a timer.
            tryAgain?.cancel()
            tryAgain = nil
            retries += 1
            guard place == .everywhere || retries <= 3 else { return }
            let work = DispatchWorkItem { MainActor.assumeIsolated { RemoteDirectCenter.shared.follow() } }
            tryAgain = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
            return
        }
        portsLeft.removeFirst()
        let address: String? = if case .tailscale(let number) = place { number } else { nil }
        guard let made = Self.listener(RemoteTCP.parameters, on: port, at: address) else { return listen() }
        listener = made
        made.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
        made.stateUpdateHandler = { [weak self, weak made] state in
            MainActor.assumeIsolated {
                guard let self, let made, self.listener === made else { return }
                switch state {
                case .ready:
                    self.retries = 0
                    self.port = number
                    self.sayWhoThisIs()
                    self.changed()
                case _ where self.said != nil && Self.isRefusedByBonjour(state): self.listenWithoutBonjour()
                case .failed:
                    self.stopListening()
                    self.listen()
                default: break
                }
            }
        }
        made.serviceRegistrationUpdateHandler = { [weak self, weak made] change in
            MainActor.assumeIsolated {
                guard let self, let made, self.listener === made, case .add = change else { return }
                self.refusals = 0
            }
        }
        sayWhoThisIs()
        made.start(queue: .main)
    }

    /// macOS' question about the local network is open or was answered with Don't Allow, or its Bonjour service just restarts. That ends the
    /// whole listener, Tailscale too, on every port alike.
    nonisolated static func isRefusedByBonjour(_ state: NWListener.State) -> Bool {
        switch state {
        case .failed(.dns), .waiting(.dns): true
        default: false
        }
    }

    /// Reached at its addresses all the same, and Bonjour is tried again later: each time takes the listener away for a moment.
    private func listenWithoutBonjour() {
        refusals += 1
        sayAgain?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { RemoteDirectCenter.shared.mayBeSaidAgain() } }
        sayAgain = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseOfBonjour(after: refusals), execute: work)
        move()
    }

    /// Half a minute, then twice as long each time, up to half an hour: after Don't Allow it stays that way.
    nonisolated static func pauseOfBonjour(after refusals: Int) -> TimeInterval { min(30 * pow(2, Double(max(refusals, 1) - 1)), 1800) }

    /// The pause is over, or macOS lets Aere look for others: then it lets it be found too.
    func mayBeSaidAgain() {
        guard sayAgain != nil else { return }
        sayAgain?.cancel()
        sayAgain = nil
        sayWhoThisIs()
    }

    /// No `newConnectionLimit`: that is how many connections it takes in all, not at once, and then it is deaf. `take` sees to how many there are.
    /// `address`: only there. Nil: at every address of this Mac.
    nonisolated static func listener(_ parameters: NWParameters, on port: NWEndpoint.Port, at address: String? = nil) -> NWListener? {
        guard let address else { return try? NWListener(using: parameters, on: port) }
        parameters.requiredLocalEndpoint = .hostPort(host: .init(address), port: port)
        return try? NWListener(using: parameters)
    }

    /// The Bonjour record: a mark of this Mac's key, and only while the page is open its name and where it is on Tailscale. None while it
    /// listens on Tailscale alone: Bonjour makes macOS ask about the local network. Called whenever one of these may have changed.
    func sayWhoThisIs() {
        Task { @MainActor [weak self] in
            guard let identity = await RemoteMac.identity(), let self, let listener = self.listener, self.place == .everywhere, self.sayAgain == nil else { return }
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
        guard case .hostPort(let host, _) = connection.endpoint else { return connection.cancel() }
        // Only from another machine: a program here, a chat's agent say, has no business on this line.
        if RemoteMac.isOwn(host) { return connection.cancel() }
        // With the page open whoever asks may, and from the local network nobody may without it.
        guard !isLooking, answersOwnMachines, let number = RemoteMac.tailscaleNumber(host) else {
            guard place == .everywhere else { return connection.cancel() }
            connection.start(queue: .main)
            return begin(connection)
        }
        hold(connection, from: number)
    }

    private func begin(_ connection: NWConnection, ownMachine: String? = nil) {
        let socket = RemoteTCP(connection), line = take(socket)
        line.ownMachine = ownMachine
        line.start()
        socket.begin()
    }

    /// Connections nothing was read from yet, by the number they come from: until Tailscale has said whose machine that is. They have no
    /// line, so they take nobody's place there.
    private var held: [String: Int] = [:]
    static let maxHeld = 32, maxHeldOfOne = 4

    private func hold(_ connection: NWConnection, from number: String) {
        guard held[number, default: 0] < Self.maxHeldOfOne, held.values.reduce(0, +) < Self.maxHeld else { return connection.cancel() }
        held[number, default: 0] += 1
        let isOpenToAll = place == .everywhere
        var isHeld = true
        /// False: it was let go already.
        func letGo() -> Bool {
            guard isHeld else { return false }
            isHeld = false
            connection.stateUpdateHandler = nil
            held[number] = held[number].flatMap { $0 > 1 ? $0 - 1 : nil }
            return true
        }
        func decide(_ name: String?) {
            guard letGo() else { return }
            if name != nil || isOpenToAll { begin(connection, ownMachine: name) } else { connection.cancel() }
        }
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    let reached: String? = if case .hostPort(let host, _)? = connection.currentPath?.localEndpoint { RemoteMac.tailscaleNumber(host) } else { nil }
                    Task { @MainActor in decide(await self?.ownMachine(number, reaching: reached)) }
                case .failed, .cancelled: if letGo() { connection.cancel() }
                default: break
                }
            }
        }
        connection.start(queue: .main)
        // A machine that is known here doesn't wait long for a Tailscale that keeps silent.
        DispatchQueue.main.asyncAfter(deadline: .now() + (isOpenToAll ? 2 : 8)) { MainActor.assumeIsolated { decide(nil) } }
    }

    private var ownMachines: (known: RemoteSSH.TailscaleOwn, at: TimeInterval)?
    private var askingTailscale: Task<RemoteSSH.TailscaleOwn, Never>?
    /// (Tests) What Tailscale says. Nil: nothing.
    static var tailscaleStatus: () async -> Data? = { await RemoteCommand.tailscale(["status", "--json"])?.output }

    /// Tailscale's name for the machine with this number, if it is the same person's as this Mac. `reached`: where it came to.
    func ownMachine(_ number: String, reaching reached: String?) async -> String? {
        // Whoever knocks again and again starts a program here only twice a minute. A machine that was just added waits that long at most.
        if let ownMachines, ProcessInfo.processInfo.systemUptime - ownMachines.at < 30 { return ownMachines.known.name(of: number, reaching: reached) }
        let asking = askingTailscale ?? Task { await Self.tailscaleStatus().map(RemoteSSH.tailscaleOwn) ?? .init() }
        askingTailscale = asking
        let known = await asking.value
        // Otherwise somebody who waited for the same was faster, or Tailscale came on or went meanwhile and this counts no more.
        if askingTailscale == asking {
            askingTailscale = nil
            ownMachines = (known, ProcessInfo.processInfo.systemUptime)
        }
        return ownMachines?.known.name(of: number, reaching: reached)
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
            case .whoAreYou: line.say(.me(self.isLooking || line.ownMachine != nil ? self.nearby(identity) : nil))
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
        ownMachines = nil
        askingTailscale = nil
        held = [:]
        retries = 0
        refusals = 0
        sayAgain?.cancel()
        sayAgain = nil
        isMoving = false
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
