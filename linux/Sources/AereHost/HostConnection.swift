//
//  HostConnection.swift
//
//  (Linux host, 2026-12-23) One device's connection to this machine: first the handshake, then numbered events out and requests
//  in, as on a Mac (RemoteHostConnection.swift, RemoteHostActions.swift).
//

import AereAgentKit
import Foundation

@MainActor
final class HostConnection {
    private(set) var device: String?
    private(set) var watched: Set<UUID> = []
    static let maxWatched = 8

    private unowned let center: HostCenter
    private let sendLine: (Data) -> Void
    private let close: () -> Void
    private var handshake: RemoteHostHandshake?
    /// It was new when it began, and counted (`HostDevices.mayTry`).
    var isCounted = false
    private var isWaiting = false
    private var isEnded = false
    private var number = 0
    private var lastProjects: RemoteProjects?
    private lazy var ports = HostPorts { [weak self] stream, message in self?.send(.port(stream: stream, message)) }

    init(center: HostCenter, send: @escaping (Data) -> Void, close: @escaping () -> Void) {
        self.center = center
        sendLine = send
        self.close = close
        handshake = center.devices.identity.map { RemoteHostHandshake(identity: $0, name: HostDevices.machineName) }
        // One that never finishes the handshake doesn't hold a place.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.device == nil, !self.isWaiting else { return }
            self.refuse(.wrongProof)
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
            HostFiles.note("this machine's key can't be read: \(HostFiles.identity.path)")
            return refuse(.tryLater)
        }
        guard !isWaiting, let greeting = RemoteWire.read(RemoteGreeting.self, from: line) else { return }
        guard let step = handshake?.receive(greeting) else { return }
        // Before the answer goes out. One that is refused anyway doesn't count.
        if case .hello(_, _, let id, _, _, let kind) = greeting, case .send = step {
            // A phone may do less (`RemotePhoneLimits`), and nothing here holds it to that yet.
            guard RemoteDeviceKind(said: kind) == .mac else { return refuse(.hostIsOlder) }
            guard center.devices.mayTry(id, on: self) else { return refuse(.tryLater) }
        }
        switch step {
        case .send(let greeting): sendLine(RemoteWire.line(greeting))
        case .refuse(let why): refuse(why)
        case .proved(let device, let name, let kind, let code):
            guard kind == .mac else { return refuse(.hostIsOlder) }
            center.devices.proved(self, device: device, name: name, code: code)
        }
    }

    private func take(_ request: RemoteRequest) {
        switch request {
        case .ping: send(.pong)
        case .watch(let key, let have, _):
            guard watched.contains(key) || watched.count < Self.maxWatched else { return }
            // Also when it is watched already: the device missed something and wants all of it.
            watched.remove(key)
            center.watch(key, from: have, on: self)
        case .unwatch(let key):
            watched.remove(key)
            center.followStreams()
        case .seen(let key): if watched.contains(key) { center.chats[key]?.seen() }
        case .port(let stream, let message): ports.hear(message, on: stream)
        // Not offered (`RemoteEvent.grants`).
        case .stream(let stream, let message): if case .open = message { send(.stream(stream, .shut(problem: .refused))) }
        case .askGrant(let id, _): send(.done(id: id, problem: "That machine can't do that."))
        // An agent here can't use the browser there yet.
        case .offersBrowser, .browseWaits, .browsed: break
        // Only on a direct connection, which this machine has none of.
        case .mutual, .forgetMe, .askAgain: break
        // Not offered (`RemoteProjects.showsMedia`): only a phone asks, and none gets in here.
        case .media(let id, _, _): send(.media(id: id, RemoteMedia(.there)))
        case .artifact(let id, _, _): send(.artifact(id: id, RemoteArtifact(.missing)))
        case .projectSettings(let id, _): send(.projectSettings(id: id, nil))
        case .file(let id, _): send(.file(id: id, RemoteFileState(have: 0, problem: "That machine takes no files from a phone.")))
        case .folders(let id, let path): send(.folders(id: id, RemoteFolderLook.list(path, home: HostFiles.home.path, recent: center.projects.reversed().map(\.folder))))
        // For phones, which it doesn't let in.
        case .usage, .notes, .note, .plugins, .settings: break
        case .artifactEdit(let id, _, _, _): send(.done(id: id, problem: "That machine keeps no artifacts."))
        // (Its agents are reached by the person's own `ssh`, and use that themselves.)
        case .stopWork(let id, _, _): send(.done(id: id, problem: nil))
        case .update(let id, _): send(.done(id: id, problem: "Aere on that machine is updated there."))
        case .changeNote(let id, _): send(.done(id: id, problem: "That machine keeps no notes."))
        case .changeSetting(let id, _): send(.done(id: id, problem: "That machine can't do that."))
        case .changeKey(let id, _): send(.keyChanged(id: id, RemoteKeyAnswer(problem: "That machine keeps no keys.")))
        case .changePlugin(let id, _, _, _): send(.done(id: id, problem: "What the agents on that machine have is changed there."))
        // Not offered (`RemoteProjects.chats`): every chat here is a project's.
        case .newChat(let id, _, _, _, _, _, _, _), .option(let id, _, _, _, _), .chatFolder(let id, _, _, _): send(.done(id: id, problem: "Chats on that machine belong to a project."))
        case .stop(let id, let chat):
            // Not behind a message that is still waking an agent.
            center.chats[chat]?.stop()
            send(.done(id: id, problem: nil))
        case .send, .answer, .approve, .card, .move, .register, .project, .edit, .queue, .alerts, .tryAlert, .signIn:
            guard let id = request.pressID, id.count <= 100, let device else { return }
            let devices = center.devices, center = center
            // Outer nil: not done yet.
            if let done = devices.presses[device]?.answer(to: id) { return send(.done(id: id, problem: done)) }
            let earlier = devices.work[device]
            devices.work[device] = Task { [weak self] in
                await earlier?.value
                guard devices.isAllowed(device) else { return }
                // Sent twice while the first was still on its way.
                if let done = devices.presses[device]?.answer(to: id) { self?.send(.done(id: id, problem: done)); return }
                let problem = await Self.perform(request, center: center)?.words
                devices.presses[device, default: RemotePresses()].note(id, problem: problem)
                // The connection may have been made again meanwhile.
                for connection in center.connections where connection.device == device { connection.send(.done(id: id, problem: problem)) }
            }
        }
    }

    /// Nil: done.
    private static func perform(_ request: RemoteRequest, center: HostCenter) async -> HostRefusal? {
        switch request {
        case .send(_, let project, let chat, let text, _, _, let asked, _): return await center.send(text, to: chat, in: project, asked: asked)
        case .answer(_, let key, let request, let option, let words):
            guard let chat = center.chats[key] else { return .goneChat }
            guard words?.allSatisfy({ $0.count <= RemoteWire.maxMessageCharacters }) ?? true else { return .init("That answer is too long.") }
            return chat.answer(request, option: option, words: words) ? nil : .notWaiting
        case .move(_, let key, let request, let back):
            guard let chat = center.chats[key] else { return .goneChat }
            return chat.move(request, back: back) ? nil : .notWaiting
        case .card(_, _, let card, let action, let words): return center.press(card: card, action: action, words: words)
        case .project(_, let change):
            switch change {
            case .add(let folder, let name, let agent, _, _):
                if case .failure(let why) = center.addProject(folder: folder, name: name, agent: agent.flatMap(HostAgentKind.init)) { return why }
                return nil
            case .rename(let id, let name): return center.rename(id, to: name)
            case .remove(let id): return await center.remove(id)
            case .makeFolder(let path): return RemoteFolderLook.make(path, home: HostFiles.home.path).map { HostRefusal($0) }
            case .lookForAgents:
                await center.lookForAgents()
                return nil
            case .mute, .archive, .unarchive, .icon, .newCoordinator, .folder, .part, .agentItem, .disallow, .instruct, .model, .modelEffort, .resetModels, .agentsMay, .agentChange: return .init("That machine can't do that.")
            }
        // The person's own SSH let them in: there is no key to write down.
        case .register: return .init("A setup link can't be used for a Linux machine.")
        case .edit, .queue, .alerts, .tryAlert, .signIn, .approve: return .init("That machine can't do that.")
        case .watch, .unwatch, .seen, .stop, .stopWork, .folders, .chatFolder, .projectSettings, .media, .artifact, .file, .usage, .notes, .note, .changeNote, .plugins, .changePlugin, .settings, .changeSetting, .changeKey, .artifactEdit, .newChat, .option, .port, .stream, .askGrant, .offersBrowser, .browseWaits, .browsed, .mutual, .forgetMe, .askAgain, .ping, .update: return nil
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
        sendLine(RemoteWire.line(RemoteGreeting.welcome(app: HostFiles.version)))
        show(HostOut.projects(center))
        // Which agents are here is on its way: `show` says it again when it is known.
        Task {
            await center.agents.look()
            show(HostOut.projects(center))
        }
    }

    func refuse(_ why: RemoteRefusal) {
        guard !isEnded else { return }
        sendLine(RemoteWire.line(RemoteGreeting.refused(why)))
        isEnded = true
        close()
    }

    func end(_ why: RemoteEnding) {
        guard !isEnded else { return }
        guard device != nil else { return refuse(.notOpen) }
        send(.ended(why))
        isEnded = true
        ports.endAll()
        close()
    }

    /// The socket is gone.
    func closed() {
        isEnded = true
        ports.endAll()
        center.closed(self)
    }

    func send(_ event: RemoteEvent) {
        guard !isEnded, device != nil else { return }
        number += 1
        sendLine(RemoteWire.line(RemoteNumbered(n: number, event: event)))
    }

    func startWatching(_ key: UUID) { watched.insert(key) }

    func show(_ projects: RemoteProjects) {
        guard projects != lastProjects else { return }
        lastProjects = projects
        send(.projects(projects))
    }
}
