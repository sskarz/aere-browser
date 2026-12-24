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
    /// The chats on the device's screen.
    private(set) var watched: Set<UUID> = []
    /// The chats a device may look at together (a window shows two).
    static let maxWatched = 8

    /// The agents here may use its browser (`RemoteHostBrowsers`), as far as its person lets them.
    private(set) var offersBrowser = false
    private(set) var lastHeard = Date()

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
    /// The sites of this Mac that are open there.
    private lazy var ports = RemoteHostPorts { [weak self] stream, message in self?.send(.port(stream: stream, message)) }

    init(host: RemoteHost, send: @escaping (Data) -> Void, close: @escaping () -> Void) {
        self.host = host
        sendLine = send
        self.close = close
        Task { @MainActor [weak self] in
            let identity = await RemoteMac.identity()
            guard let self, !self.isEnded else { return }
            guard let identity else { return self.refuse(.tryLater) }
            self.identity = identity
            self.handshake = RemoteHostHandshake(identity: identity, name: RemoteMac.name)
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
        guard !isWaiting, let greeting = RemoteWire.read(RemoteGreeting.self, from: line), let step = handshake?.receive(greeting) else { return }
        switch step {
        case .send(let greeting): sendLine(RemoteWire.line(greeting))
        case .refuse(let why): refuse(why)
        case .proved(let device, let name, let code): host?.proved(self, device: device, name: name, code: code)
        }
    }

    private func take(_ request: RemoteRequest) {
        switch request {
        case .ping: send(.pong)
        case .watch(let key, let have):
            guard watched.contains(key) || watched.count < Self.maxWatched else { return }
            // Also when it is watched already: the device missed something and wants all of it.
            watched.remove(key)
            host?.watch(key, from: have, on: self)
        case .unwatch(let key):
            watched.remove(key)
            host?.followStreams()
        case .seen(let key):
            guard watched.contains(key) else { return }
            RemoteHostActions.seen(key)
        case .port(let stream, let message):
            guard let device, let host, host.isStillAllowed(device) else { return }
            ports.hear(message, on: stream)
        case .offersBrowser(let offers):
            offersBrowser = offers
            if offers { RemoteHostBrowsers.shared.sayOpen(to: self) } else { RemoteHostBrowsers.shared.ended(self) }
        case .browseWaits, .browsed:
            guard let device else { return }
            RemoteHostBrowsers.shared.hear(request, from: device)
        case .stop:
            // Not behind a message that is still waking an agent.
            guard let id = request.pressID, let device else { return }
            Task { @MainActor [weak self] in self?.send(.done(id: id, problem: await RemoteHostActions.perform(request, device: device))) }
        case .send, .answer, .card, .move, .register, .project:
            guard let id = request.pressID, id.count <= 100, let device, let host else { return }
            // Outer nil: not done yet.
            if let done = host.presses[device]?.answer(to: id) { return send(.done(id: id, problem: done)) }
            let earlier = host.work[device]
            host.work[device] = Task { @MainActor [weak self] in
                await earlier?.value
                guard host.isStillAllowed(device) else { return }
                // Sent twice while the first was still on its way.
                if let done = host.presses[device]?.answer(to: id) { self?.send(.done(id: id, problem: done)); return }
                let problem = await RemoteHostActions.perform(request, device: device)
                host.presses[device, default: RemotePresses()].note(id, problem: problem)
                // The connection may have been made again meanwhile.
                for connection in host.connections where connection.device == device { connection.send(.done(id: id, problem: problem)) }
            }
        }
    }

    // MARK: Out

    func wait(_ code: String) {
        isWaiting = true
        sendLine(RemoteWire.line(RemoteGreeting.waiting(code: code)))
    }

    func welcome(_ device: String) {
        guard !isEnded else { return }
        isWaiting = false
        self.device = device
        sendLine(RemoteWire.line(RemoteGreeting.welcome(app: RemoteMac.appVersion)))
        show(RemoteHostChats.projects())
        host?.followPullStates()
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
        ports.endAll()
        offersBrowser = false
        RemoteHostBrowsers.shared.ended(self)
        close()
    }

    /// The socket is gone.
    func closed() {
        isEnded = true
        ports.endAll()
        offersBrowser = false
        RemoteHostBrowsers.shared.ended(self)
        host?.closed(self)
    }

    func send(_ event: RemoteEvent) {
        guard !isEnded, device != nil else { return }
        number += 1
        sendLine(RemoteWire.line(RemoteNumbered(n: number, event: event)))
    }

    func watches(_ key: UUID) -> Bool { watched.contains(key) }
    func startWatching(_ key: UUID) { watched.insert(key) }

    func show(_ projects: RemoteProjects) {
        guard projects != lastProjects else { return }
        lastProjects = projects
        send(.projects(projects))
    }
}

extension RemoteHost {
    func isStillAllowed(_ device: String) -> Bool { isSharing && devices.contains { $0.id == device } }
}
