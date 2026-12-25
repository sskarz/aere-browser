//
//  RemoteTCP.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) The network under a direct connection: one TCP connection as `RemoteDirectSocket`, and
//  `RemoteDialer`, which tries every place a Mac may be at once and takes the first that really is that Mac.
//

import AereAgentKit
import AppKit
import Network

@MainActor
final class RemoteTCP: RemoteDirectSocket {
    var onData: ((Data) -> Void)?
    var onEnd: (() -> Void)?
    private let connection: NWConnection
    private var isOver = false

    /// `connection` is started and ready, or was just accepted.
    init(_ connection: NWConnection) { self.connection = connection }

    /// A dead line is noticed by the system itself within about half a minute, also by the side that only listens.
    nonisolated static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 30
        tcp.connectionTimeout = 8
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        // The person's own networks: never through a proxy that sees which Mac talks to which.
        parameters.preferNoProxies = true
        return parameters
    }

    /// After `onData` and `onEnd` are set.
    func begin() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.end()
                default: break
                }
            }
        }
        read()
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isOver else { return }
                if let data, !data.isEmpty { self.onData?(data) }
                if isComplete || error != nil { return self.end() }
                if !self.isOver { self.read() }
            }
        }
    }

    func send(_ data: Data) {
        guard !isOver else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            MainActor.assumeIsolated { self?.end() }
        })
    }

    private func end() {
        guard !isOver else { return }
        isOver = true
        connection.cancel()
        onEnd?()
    }

    func close() {
        guard !isOver else { return }
        isOver = true
        let connection = connection
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        // The other side may never take the rest.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
    }
}

/// Reaches for one Mac in every place it may be.
@MainActor
final class RemoteDialer {
    /// Bonjour's own word for "macOS doesn't let this app look at the local network".
    nonisolated static let policyDenied: DNSServiceErrorType = -65_570
    static var seconds: TimeInterval = 10
    /// (Tests) Instead of the network.
    static var override: ((RemoteDirectRoute, String?) async -> Result<RemoteDirectLine, RemoteTrouble>)?

    private var attempts: [Attempt] = []
    private var troubles: [(why: RemoteTrouble, isTailscale: Bool)] = []
    private var done: ((Result<RemoteDirectLine, RemoteTrouble>) -> Void)?
    private let sign: String?, host: String?

    private init(sign: String?, host: String?) { (self.sign, self.host) = (sign, host) }

    private struct Place {
        let endpoint: NWEndpoint
        let isTailscale: Bool
        /// A port Aere might have there today: nobody at one of these says nothing about the Mac.
        let isGuess: Bool
        init(_ endpoint: NWEndpoint, isTailscale: Bool = false, isGuess: Bool = false) {
            (self.endpoint, self.isTailscale, self.isGuess) = (endpoint, isTailscale, isGuess)
        }
    }

    /// `sign`: only the Mac with that one will do (`RemoteDirect.sign`), wherever it answers. Nil: whichever Aere answers first.
    /// `host`: its key, once it is known: then it proves that it is the one, before this Mac says anything of itself.
    static func line(to route: RemoteDirectRoute, sign: String?, host: String? = nil, bonjour: NWEndpoint? = nil) async -> Result<RemoteDirectLine, RemoteTrouble> {
        if let override { return await override(route, sign) }
        guard RemoteDirectCenter.mayUseTheNetwork else { return .failure(.unreachable) }
        // Found anew on the network, whatever address it has today, then the addresses it had.
        var places: [Place] = []
        if let bonjour { places.append(Place(bonjour)) } else if let sign { places.append(Place(.service(name: sign, type: RemoteDirect.service, domain: "local.", interface: nil))) }
        for one in route.places(everyPort: sign != nil) {
            guard let port = NWEndpoint.Port(rawValue: one.port) else { continue }
            places.append(Place(.hostPort(host: .init(one.address), port: port), isTailscale: one.isTailscale, isGuess: one.port != route.port))
        }
        guard !places.isEmpty else { return .failure(.unreachable) }
        let dialer = RemoteDialer(sign: sign, host: host)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                dialer.start(places, mayBeAsked: bonjour != nil) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor in dialer.finish(.failure(.unreachable)) }
        }
    }

    /// `mayBeAsked`: the person just pressed Connect, and macOS may ask them now whether Aere may look at the network.
    private func start(_ places: [Place], mayBeAsked: Bool, done: @escaping (Result<RemoteDirectLine, RemoteTrouble>) -> Void) {
        self.done = done
        reach(places)
        if mayBeAsked { return follow(places, asked: false, silent: 0, waited: 0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds) { [weak self] in
            MainActor.assumeIsolated { self?.giveUp() }
        }
    }

    /// How long macOS' question may stay open.
    static let patience: TimeInterval = 60
    /// Nothing says that macOS asks but this: its question takes the keyboard from every window of Aere, and no other app came in front
    /// (the person may be looking at the other Mac's screen).
    private static var macOSAsks: Bool {
        guard NSApp.keyWindow == nil else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication, front != .current else { return true }
        return front.activationPolicy != .regular
    }

    /// While macOS asks, nothing gets through, and that says nothing about the other Mac: its time starts with the answer.
    private func follow(_ places: [Place], asked: Bool, silent: TimeInterval, waited: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.done != nil else { return }
                let waited = waited + 0.5, silent = silent + 0.5
                if Self.macOSAsks, waited < Self.patience { return self.follow(places, asked: true, silent: 0, waited: waited) }
                if asked, !Self.macOSAsks {
                    self.wasAsked = true
                    self.reachAgain(places)
                } else if silent >= Self.seconds || Self.macOSAsks {
                    return self.giveUp(unanswered: Self.macOSAsks)
                } else if self.wasAsked, silent.truncatingRemainder(dividingBy: 2) == 0, !self.attempts.contains(where: \.isAnswered) {
                    self.reachAgain(places)
                }
                self.follow(places, asked: false, silent: silent, waited: waited)
            }
        }
    }

    /// macOS asked, and has its answer. A connection made right after the yes stayed silent for ten seconds once (macOS 27, after a
    /// question that was open for 46), and the next one was through at once. So it dials every two seconds until something answers.
    private var wasAsked = false

    /// Not over Tailscale: macOS doesn't ask about that, and the first contact there can take longer than two seconds.
    private func reachAgain(_ places: [Place]) {
        attempts.filter { !$0.isTailscale }.forEach { $0.cancel() }
        attempts.removeAll { !$0.isTailscale }
        // What was said before the answer counts no more.
        troubles.removeAll { !$0.isTailscale }
        reach(places.filter { !$0.isTailscale })
    }

    private func giveUp(unanswered: Bool = false) {
        guard done != nil else { return }
        let why = Self.best(troubles.map(\.why) + attempts.compactMap(\.soFar))
        finish(.failure(why == .unreachable && (unanswered || RemoteNearbyFinder.shared.isDenied) ? .localNetworkOff : why))
    }

    private func reach(_ places: [Place]) {
        let new = places.map { Attempt($0.endpoint, sign: sign, host: host, isTailscale: $0.isTailscale, isGuess: $0.isGuess) }
        attempts += new
        for attempt in new {
            attempt.onDone = { [weak self, weak attempt] result in
                guard let self, let attempt else { return }
                self.attempts.removeAll { $0 === attempt }
                switch result {
                case .success: self.finish(result)
                case .failure(let why):
                    // With Tailscale off here its numbers lead to the internet provider, and a "no" from there says nothing about the Mac.
                    let isNobody = why == .nothingAnswers && (attempt.isGuess || attempt.isTailscale && !RemoteMac.isOnTailscale)
                    self.troubles.append((isNobody ? .unreachable : why, attempt.isTailscale))
                    if self.attempts.isEmpty { self.finish(.failure(Self.best(self.troubles.map(\.why)))) }
                }
            }
        }
        for attempt in new { attempt.start() }
    }

    private func finish(_ result: Result<RemoteDirectLine, RemoteTrouble>) {
        guard let done else {
            if case .success(let line) = result { line.close() }
            return
        }
        self.done = nil
        attempts.forEach { $0.cancel() }
        attempts = []
        done(result)
    }

    /// The reason that says the most: what a Mac answered, before what the network says, before silence.
    static func best(_ troubles: [RemoteTrouble]) -> RemoteTrouble {
        let order: [RemoteTrouble] = [.thisMacNeedsUpdate, .hostNeedsUpdate, .nothingAnswers, .localNetworkOff, .offline]
        return order.first(where: troubles.contains) ?? .unreachable
    }

    /// One place.
    @MainActor
    private final class Attempt {
        var onDone: ((Result<RemoteDirectLine, RemoteTrouble>) -> Void)?
        /// Why it isn't there yet.
        private(set) var soFar: RemoteTrouble?
        private let connection: NWConnection
        private let sign: String?, host: String?
        let isTailscale: Bool, isGuess: Bool
        private var line: RemoteDirectLine?
        var isAnswered: Bool { line != nil }

        init(_ place: NWEndpoint, sign: String?, host: String?, isTailscale: Bool, isGuess: Bool) {
            self.host = host
            self.isTailscale = isTailscale
            self.isGuess = isGuess
            connection = NWConnection(to: place, using: RemoteTCP.parameters)
            self.sign = sign
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in MainActor.assumeIsolated { self?.changed(state) } }
            connection.start(queue: .main)
        }

        private func changed(_ state: NWConnection.State) {
            switch state {
            case .ready: meet()
            case .waiting(let error):
                let why = Self.trouble(error, connection.currentPath)
                soFar = why
                // The question whether Aere may look at the network may be on screen now, and a name on this network is still asked for.
                // Everything else has said no.
                if why == .nothingAnswers { fail(why) }
            case .failed(let error): fail(Self.trouble(error, connection.currentPath))
            default: break
            }
        }

        private static func trouble(_ error: NWError, _ path: NWPath?) -> RemoteTrouble {
            if path?.unsatisfiedReason == .localNetworkDenied { return .localNetworkOff }
            switch error {
            case .dns(let code) where code == RemoteDialer.policyDenied: return .localNetworkOff
            case .posix(.ECONNREFUSED), .posix(.ECONNRESET): return .nothingAnswers
            case .posix(.ENETDOWN), .posix(.ENETUNREACH): return path?.status == .satisfied ? .unreachable : .offline
            default: return .unreachable
            }
        }

        /// Something answers: is it Aere, and the right one?
        private func meet() {
            let socket = RemoteTCP(connection), line = RemoteDirectLine(.dials, socket: socket)
            self.line = line
            line.onEnd = { [weak self] end in
                let trouble: RemoteTrouble = switch end {
                case .problem(.otherVersion(let theirs)): theirs > RemoteSecureLine.spoken ? .thisMacNeedsUpdate : .hostNeedsUpdate
                case .problem, .closed: .nothingAnswers
                }
                self?.fail(trouble)
            }
            line.onOpen = { [weak self, weak line] in
                guard let self, let line else { return }
                guard let sign = self.sign else { return self.win() }
                line.say(.areYou(sign: sign))
            }
            line.onWord = { [weak self, weak line] word in
                guard let self, case .itsMe(let proof) = word else { return }
                // Another Mac has that address now, or says it is this one.
                guard let proof, let binding = line?.binding, self.host.map({ RemoteIdentity.isPresence(proof, of: $0, on: binding) }) ?? true else {
                    return self.fail(.unreachable)
                }
                self.win()
            }
            line.start()
            socket.begin()
        }

        private func win() {
            guard let line, let onDone else { return }
            self.onDone = nil
            line.onOpen = nil
            line.onWord = nil
            line.onEnd = nil
            self.line = nil
            onDone(.success(line))
        }

        private func fail(_ why: RemoteTrouble) {
            guard let onDone else { return }
            self.onDone = nil
            cancel()
            onDone(.failure(why))
        }

        func cancel() {
            onDone = nil
            connection.stateUpdateHandler = nil
            if let line { line.close() }
            line = nil
            connection.cancel()
        }
    }
}
