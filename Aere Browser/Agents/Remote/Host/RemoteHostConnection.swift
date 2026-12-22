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
    /// What was last sent of each chat on the device's screen; nil: it was gone.
    private(set) var watched: [UUID: RemoteChat?] = [:]
    /// The chats a device may look at together (a window shows two).
    static let maxWatched = 8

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
        case .watch(let key):
            guard watched[key] != nil || watched.count < Self.maxWatched else { return }
            // Also when it is watched already: the device missed something and wants all of it.
            let chat = RemoteHostChats.chat(key)
            watched[key] = .some(chat)
            send(chat.map { .chat($0) } ?? .gone(chat: key))
        case .unwatch(let key): watched[key] = nil
        case .stop:
            // Not behind a message that is still waking an agent.
            guard let id = request.pressID, let device else { return }
            Task { @MainActor [weak self] in self?.send(.done(id: id, problem: await RemoteHostActions.perform(request, device: device))) }
        case .send, .answer, .card, .move, .register:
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
        close()
    }

    /// The socket is gone.
    func closed() {
        isEnded = true
        host?.closed(self)
    }

    private func send(_ event: RemoteEvent) {
        guard !isEnded, device != nil else { return }
        number += 1
        sendLine(RemoteWire.line(RemoteNumbered(n: number, event: event)))
    }

    func watches(_ key: UUID) -> Bool { watched[key] != nil }

    func show(_ projects: RemoteProjects) {
        guard projects != lastProjects else { return }
        lastProjects = projects
        send(.projects(projects))
    }

    func show(_ chat: RemoteChat?, key: UUID) {
        guard let last = watched[key] else { return }
        guard var chat else {
            if last != nil { send(.gone(chat: key)) }
            watched[key] = .some(nil)
            return
        }
        guard var last, last.project == chat.project else {
            watched[key] = chat
            return send(.chat(chat))
        }
        // The turn's clock runs there by itself: only a new turn, or its end, is news.
        if chat.state.turn == last.state.turn { chat.state.turnSeconds = last.state.turnSeconds }
        guard let change = last.change(to: chat), last.apply(change) else { return }
        watched[key] = last
        send(.changed(change))
    }
}

extension RemoteHost {
    func isStillAllowed(_ device: String) -> Bool { isSharing && devices.contains { $0.id == device } }
}
