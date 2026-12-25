//
//  RemoteNearbyFinder.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) The machines the person could connect, for the Your Machines page: those whose page is open too,
//  found on this network (Bonjour), and those on the person's Tailscale network, also where Aere doesn't answer. Looks only while the
//  page is open.
//

import AereAgentKit
import AppKit
import Network

@MainActor
final class RemoteNearbyFinder {
    static let shared = RemoteNearbyFinder()
    static let didChange = Notification.Name("aere.remoteNearbyFinder.didChange")

    struct Found: Equatable, Identifiable {
        var name: String
        var kind: RemoteMachineKind
        /// Nil: Aere doesn't answer there, so it can't be connected now.
        var sign: String?
        var route: RemoteDirectRoute
        /// Where Bonjour sees it.
        var place: NWEndpoint?
        var isOverTailscale = false
        var id: String { sign ?? "tailscale \(route.addresses.first ?? name)" }
        var isReady: Bool { sign != nil }

        /// The same machine, which didn't answer then. Its name alone doesn't say so: colleagues have a "MacBook Pro" too.
        func isSame(as other: Found) -> Bool {
            if let sign, let theirs = other.sign { return sign == theirs }
            return route.addresses.contains(where: other.route.addresses.contains)
        }

        /// The same name, and nothing that says it is another machine.
        fileprivate func mayBe(_ other: Found) -> Bool {
            guard name.caseInsensitiveCompare(other.name) == .orderedSame else { return false }
            let mine = route.addresses.filter(RemoteWhere.isTailscale), theirs = other.route.addresses.filter(RemoteWhere.isTailscale)
            return mine.isEmpty || theirs.isEmpty || mine.contains(where: theirs.contains)
        }
    }

    private(set) var found: [Found] = []
    /// macOS doesn't let Aere look at the network.
    private(set) var isDenied = false
    private(set) var isOffline = false
    /// (Tests) Instead of looking.
    static var override: [Found]?

    private var browser: NWBrowser?
    private var path: NWPathMonitor?
    private var nearby: [Found] = []
    private var tailscale: [Found] = []
    private var ownSign: String?
    private var asking: Task<Void, Never>?
    private var cameBack: NSObjectProtocol?
    private(set) var isOn = false

    private init() {}

    func start() {
        guard !isOn else { return }
        isOn = true
        if let found = Self.override {
            self.found = found
            return changed()
        }
        guard RemoteDirectCenter.mayUseTheNetwork else { return }
        browse()
        // macOS says nothing when its switch for the local network was turned on in System Settings.
        cameBack = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if RemoteNearbyFinder.shared.isDenied { RemoteNearbyFinder.shared.lookAgain() } }
        }
        let path = NWPathMonitor()
        self.path = path
        path.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                let offline = path.status != .satisfied && path.unsatisfiedReason != .localNetworkDenied
                guard offline != self.isOffline else { return }
                self.isOffline = offline
                self.changed()
            }
        }
        path.start(queue: .main)
        asking = Task { @MainActor [weak self] in
            self?.ownSign = await RemoteMac.identity().map { RemoteDirect.sign(of: $0.id) }
            self?.merge()
            while !Task.isCancelled {
                // Tailscale may have been switched on or off here.
                RemoteDirectCenter.shared.sayWhoThisIs()
                await self?.askTailscale()
                try? await Task.sleep(for: .seconds(6))
            }
        }
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        asking?.cancel()
        asking = nil
        if let cameBack { NotificationCenter.default.removeObserver(cameBack) }
        cameBack = nil
        browser?.cancel()
        browser = nil
        path?.cancel()
        path = nil
        nearby = []
        tailscale = []
        found = []
        isDenied = false
        isOffline = false
    }

    /// The person allowed it in System Settings, or wants it looked at now.
    func lookAgain() {
        guard isOn, Self.override == nil, RemoteDirectCenter.mayUseTheNetwork else { return }
        browser?.cancel()
        browser = nil
        browse()
    }

    private func changed() {
        RemotePairing.shared.look(among: found)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// (Tests) Now these are there.
    func show(_ found: [Found]) {
        self.found = found
        changed()
    }

    // MARK: This network

    private func browse() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let made = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteDirect.service, domain: nil), using: parameters)
        browser = made
        made.stateUpdateHandler = { [weak self, weak made] state in
            MainActor.assumeIsolated {
                guard let self, let made, self.browser === made else { return }
                switch state {
                case .ready:
                    self.setDenied(false)
                    RemoteDirectCenter.shared.mayBeSaidAgain()
                case .waiting(.dns(RemoteDialer.policyDenied)), .failed(.dns(RemoteDialer.policyDenied)): self.setDenied(true)
                case .failed:
                    // The system's Bonjour service was restarted, say.
                    self.browser = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { if self.isOn, self.browser == nil { self.browse() } } }
                default: break
                }
            }
        }
        made.browseResultsChangedHandler = { [weak self, weak made] results, _ in
            MainActor.assumeIsolated {
                guard let self, let made, self.browser === made else { return }
                self.nearby = results.compactMap { result in
                    guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                          let it = RemoteDirect.nearby(service: name, record: record.dictionary) else { return nil }
                    return Found(name: it.name, kind: RemoteMachineKind(said: it.kind), sign: it.sign, route: it.route, place: result.endpoint)
                }
                self.merge()
            }
        }
        made.start(queue: .main)
    }

    private func setDenied(_ denied: Bool) {
        guard denied != isDenied else { return }
        isDenied = denied
        changed()
    }

    // MARK: Tailscale

    private func askTailscale() async {
        guard let answer = await RemoteCommand.tailscale(["status", "--json"]) else { return }
        let machines = RemoteSSH.tailscaleMachines(inStatus: answer.output).filter(\.isOnline).prefix(20)
        var asked: [Found] = []
        await withTaskGroup(of: Found.self) { group in
            for machine in machines { group.addTask { await Self.ask(machine) } }
            // Each as it answers: one that keeps silent takes twenty seconds.
            for await one in group {
                asked.append(one)
                guard isOn else { continue }
                tailscale.removeAll { $0.route.addresses.first == one.route.addresses.first }
                tailscale.append(one)
                merge()
            }
        }
        guard isOn else { return }
        tailscale = asked
        merge()
    }

    private static func ask(_ machine: RemoteSSH.TailscaleMachine) async -> Found {
        let addresses = [machine.address] + (machine.number.map { [$0] } ?? [])
        var found = Found(name: machine.name, kind: RemoteMachineKind(named: machine.name), sign: nil, route: RemoteDirectRoute(addresses: addresses, port: RemoteDirect.ports.lowerBound), isOverTailscale: true)
        // Another person of that Mac may have the first port with their own Aere, which isn't looking.
        for port in RemoteDirect.ports.prefix(2) {
            let route = RemoteDirectRoute(addresses: addresses, port: port)
            guard case .success(let line) = await RemoteDialer.line(to: route, sign: nil) else { continue }
            let word = await withCheckedContinuation { (continuation: CheckedContinuation<RemoteNearby?, Never>) in
                var waits: CheckedContinuation<RemoteNearby?, Never>? = continuation
                func say(_ nearby: RemoteNearby?) {
                    waits?.resume(returning: nearby)
                    waits = nil
                }
                line.onWord = { if case .me(let nearby) = $0 { say(nearby) } }
                line.onEnd = { _ in say(nil) }
                line.say(.whoAreYou)
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { say(nil) } }
            }
            line.close()
            if let word, RemoteDirect.isSign(word.sign) {
                found.name = RemoteNames.cleaned(word.name)
                found.kind = RemoteMachineKind(said: word.kind)
                found.sign = word.sign
                found.route = route
                break
            }
        }
        return found
    }

    // MARK: One list

    private func merge() {
        let new = Self.merged(nearby: nearby, tailscale: tailscale, ownSign: ownSign)
        guard new != found else { return }
        found = new
        changed()
    }

    /// Each Mac once: found here it is reached here, and its Tailscale address is kept for later.
    static func merged(nearby: [Found], tailscale: [Found], ownSign: String?) -> [Found] {
        var out: [Found] = []
        for one in nearby + tailscale where one.sign == nil || one.sign != ownSign {
            if let sign = one.sign, let at = out.firstIndex(where: { $0.sign == sign }) {
                // Aere answered there just now, on that port.
                if one.isOverTailscale {
                    let own = out[at].route.addresses
                    out[at].route = RemoteDirectRoute(addresses: own + one.route.addresses.filter { !own.contains($0) }, port: one.route.port)
                }
                continue
            }
            // Not ready over Tailscale, but found on this network.
            if one.sign == nil, out.contains(where: { $0.isReady && ($0.isSame(as: one) || $0.mayBe(one)) }) { continue }
            out.append(one)
        }
        return out.sorted { $0.isReady != $1.isReady ? $0.isReady : ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func resetForTests() {
        stop()
        Self.override = nil
    }
}
