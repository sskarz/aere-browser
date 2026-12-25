//
//  PhoneMacFinder.swift
//  AerePhoneKit
//
//  (First run, 2026-12-24) Finds the Macs on this network whose Your Machines page is open, and dials one. On the Mac
//  `RemoteNearbyFinder` and `RemoteDialer` do this; a phone has no Tailscale command to ask, and iOS asks about the local network in
//  its own way.
//

#if canImport(Network)
import AereAgentKit
import Foundation
import Network
import Observation

@MainActor @Observable
public final class PhoneMacFinder: PhoneLooking {
    public private(set) var found: [PhoneFoundMac] = []
    public private(set) var isRefused = false
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var isOn = false
    /// This look has said what is there. One that finds nothing says nothing.
    @ObservationIgnored private var hasSaid = false

    public init() {}

    public func start() {
        guard !isOn else { return }
        isOn = true
        browse()
    }

    public func stop() {
        isOn = false
        browser?.cancel()
        browser = nil
        found = []
        isRefused = false
    }

    /// What was found stays until the new look says otherwise: nothing blinks.
    public func again() {
        guard isOn else { return }
        browser?.cancel()
        browse()
    }

    private func browse() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let made = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteDirect.service, domain: nil), using: parameters)
        browser = made
        hasSaid = false
        made.stateUpdateHandler = { [weak self, weak made] state in
            MainActor.assumeIsolated {
                guard let self, let made, self.browser === made else { return }
                switch state {
                // Also while iOS still asks: it only finds nothing then.
                case .ready:
                    self.isRefused = false
                    // What an earlier look found may have gone since.
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        if self.browser === made, !self.hasSaid, !self.found.isEmpty { self.found = [] }
                    }
                case .waiting(.dns(PhoneDialer.policyDenied)), .failed(.dns(PhoneDialer.policyDenied)):
                    self.isRefused = true
                    self.found = []
                case .failed:
                    self.browser = nil
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        if self.isOn, self.browser == nil { self.browse() }
                    }
                default: break
                }
            }
        }
        made.browseResultsChangedHandler = { [weak self, weak made] results, _ in
            let macs = results.compactMap { result -> PhoneFoundMac? in
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata else { return nil }
                return RemoteDirect.nearby(service: name, record: record.dictionary).map(PhoneFoundMac.init)
            }
            MainActor.assumeIsolated {
                guard let self, let made, self.browser === made else { return }
                self.hasSaid = true
                // One that is on Wi-Fi and on a cable is there twice.
                var seen = Set<String>()
                let new = macs.filter { $0.kind != .phone && seen.insert($0.sign).inserted }.sorted { ($0.name, $0.sign) < ($1.name, $1.sign) }
                if new != self.found { self.found = new }
            }
        }
        made.start(queue: .main)
    }
}

/// One TCP connection under a direct line.
@MainActor
final class PhoneTCP: RemoteDirectSocket {
    var onData: ((Data) -> Void)?
    var onEnd: (() -> Void)?
    private let connection: NWConnection
    private var isOver = false

    /// `connection` is ready.
    init(_ connection: NWConnection) { self.connection = connection }

    static var parameters: NWParameters {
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
        // The Mac may never take the rest.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
    }
}

/// Reaches for one Mac in every place it may be and takes the first that proves to be it.
@MainActor
public final class PhoneDialer {
    /// Bonjour's own word for "iOS doesn't let this app look at the local network".
    nonisolated static let policyDenied: Int32 = -65_570

    private var attempts: [Attempt] = []
    private var troubles: [RemoteTrouble] = []
    private var done: ((Result<RemoteDirectLine, RemoteTrouble>) -> Void)?

    private init() {}

    private struct End {
        let endpoint: NWEndpoint
        let isTailscale: Bool
        init(_ endpoint: NWEndpoint, isTailscale: Bool = false) { (self.endpoint, self.isTailscale) = (endpoint, isTailscale) }
    }

    public static func line(to place: PhoneDirectPlace, seconds: Double = 10) async -> Result<RemoteDirectLine, RemoteTrouble> {
        // Found anew on the network, whatever address it has today, then the addresses it had (with Tailscale also from elsewhere).
        var ends = [End(.service(name: place.sign, type: RemoteDirect.service, domain: "local.", interface: nil))]
        ends += place.route.places(everyPort: true).compactMap { one in
            NWEndpoint.Port(rawValue: one.port).map { End(.hostPort(host: .init(one.address), port: $0), isTailscale: one.isTailscale) }
        }
        let dialer = PhoneDialer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                dialer.start(ends, place, seconds) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor in dialer.finish(.failure(.unreachable)) }
        }
    }

    private func start(_ ends: [End], _ place: PhoneDirectPlace, _ seconds: Double, done: @escaping (Result<RemoteDirectLine, RemoteTrouble>) -> Void) {
        self.done = done
        dial(ends, place)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.done != nil else { return }
                self.finish(.failure(Self.best(self.troubles + self.attempts.compactMap(\.soFar))))
            }
        }
        // A connection made right after the yes to iOS's question can stay silent for good, and the next one is through at once (seen on macOS 27,
        // lesson of `RemoteTCP`). So a Mac on this network is dialed anew until something answers. One that is known already gets the whole
        // time: from elsewhere the way to it can take longer than this to open. So does every address on Tailscale, which iOS doesn't ask about.
        guard place.host == nil else { return }
        for after in stride(from: 2.5, to: seconds - 1, by: 2.5) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.done != nil, !self.attempts.contains(where: \.isAnswered) else { return }
                    let silent = self.attempts.filter { !$0.isTailscale }
                    self.attempts.removeAll { !$0.isTailscale }
                    self.troubles += silent.compactMap(\.soFar)
                    silent.forEach { $0.cancel() }
                    self.dial(ends.filter { !$0.isTailscale }, place)
                }
            }
        }
    }

    private func dial(_ ends: [End], _ place: PhoneDirectPlace) {
        let new = ends.map { Attempt($0.endpoint, place, isTailscale: $0.isTailscale) }
        attempts += new
        for attempt in new {
            attempt.onDone = { [weak self, weak attempt] result in
                guard let self, let attempt else { return }
                attempts.removeAll { $0 === attempt }
                switch result {
                case .success: finish(result)
                case .failure(let why):
                    // With Tailscale off here its numbers lead to the phone company, and a "no" from there says nothing about the Mac.
                    let isNobody = attempt.isTailscale && why == .nothingAnswers && RemoteWhere.ownTailscaleAddresses().isEmpty
                    troubles.append(isNobody ? .unreachable : why)
                    if attempts.isEmpty { finish(.failure(Self.best(troubles))) }
                }
            }
        }
        // (One can fail at once and take itself out of the list.)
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
        [RemoteTrouble.thisMacNeedsUpdate, .hostNeedsUpdate, .nothingAnswers, .localNetworkOff, .offline].first(where: troubles.contains) ?? .unreachable
    }

    /// One place.
    @MainActor
    private final class Attempt {
        var onDone: ((Result<RemoteDirectLine, RemoteTrouble>) -> Void)?
        /// Why it isn't there yet.
        private(set) var soFar: RemoteTrouble?
        var isAnswered: Bool { line != nil }
        let isTailscale: Bool
        private let connection: NWConnection
        private let place: PhoneDirectPlace
        private var line: RemoteDirectLine?

        init(_ end: NWEndpoint, _ place: PhoneDirectPlace, isTailscale: Bool) {
            self.isTailscale = isTailscale
            connection = NWConnection(to: end, using: PhoneTCP.parameters)
            self.place = place
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in MainActor.assumeIsolated { self?.changed(state) } }
            connection.start(queue: .main)
        }

        private func changed(_ state: NWConnection.State) {
            switch state {
            case .ready: meet()
            case .waiting(let error):
                let why = trouble(error)
                soFar = why
                // A name on this network is still asked for. Everything else has said no.
                if why == .nothingAnswers { fail(why) }
            case .failed(let error): fail(trouble(error))
            default: break
            }
        }

        private func trouble(_ error: NWError) -> RemoteTrouble {
            let path = connection.currentPath
            if path?.unsatisfiedReason == .localNetworkDenied { return .localNetworkOff }
            switch error {
            case .dns(let code) where code == PhoneDialer.policyDenied: return .localNetworkOff
            case .posix(.ECONNREFUSED), .posix(.ECONNRESET): return .nothingAnswers
            case .posix(.ENETDOWN), .posix(.ENETUNREACH): return path?.status == .satisfied ? .unreachable : .offline
            default: return .unreachable
            }
        }

        /// Something answers: is it Aere, and the right one?
        private func meet() {
            let socket = PhoneTCP(connection), line = RemoteDirectLine(.dials, socket: socket)
            self.line = line
            line.onEnd = { [weak self] end in
                let why: RemoteTrouble = switch end {
                case .problem(.otherVersion(let theirs)): theirs > RemoteSecureLine.spoken ? .thisMacNeedsUpdate : .hostNeedsUpdate
                case .problem, .closed: .nothingAnswers
                }
                self?.fail(why)
            }
            line.onOpen = { [weak self, weak line] in if let self { line?.say(.areYou(sign: self.place.sign)) } }
            line.onWord = { [weak self, weak line] word in
                guard let self, case .itsMe(let proof) = word else { return }
                // Another Mac has that address now, or says it is this one.
                guard let proof, let binding = line?.binding, self.place.host.map({ RemoteIdentity.isPresence(proof, of: $0, on: binding) }) ?? true else {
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
            cancel()
            onDone(.failure(why))
        }

        func cancel() {
            onDone = nil
            connection.stateUpdateHandler = nil
            line?.close()
            line = nil
            connection.cancel()
        }
    }
}
#endif
