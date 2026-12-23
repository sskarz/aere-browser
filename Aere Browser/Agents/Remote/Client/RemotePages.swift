//
//  RemotePages.swift
//  Aere Browser
//
//  (Your Machines, step 4, 2026-12-23) "localhost:3000" in a chat of another Mac means that Mac. Its link opens here through a
//  port of this Mac's loopback address (43000 and up, so never the one a server of the person's own wants), and what the page
//  asks for goes over the line that is there anyway. The address field says "localhost:3000 on Mac mini".
//
//  A site keeps its port, so its tab works again after a relaunch. While its Mac is away the page says so.
//

import AereAgentKit
import Foundation
import Network

@MainActor
final class RemotePages {
    static let shared = RemotePages()
    static let listKey = "aere.machines.pages"
    static let isOnKey = "aere.machines.opensPages"

    /// A site of another Mac and the port it has here.
    struct Site: Codable, Equatable {
        var machine: UUID
        var port: Int
        var localPort: Int
        var lastUsed: Date
    }

    private static let firstPort = 43_000, lastPort = 43_999
    /// The oldest goes for a new one; one that wasn't opened for a month isn't listened for any more.
    private static let maxSites = 40
    private static let lifetime: TimeInterval = 30 * 24 * 3_600
    /// How long a page waits for a line that is just being made (after a relaunch, say).
    static var patience: TimeInterval = 12

    private var loaded: [Site]?
    private var listeners: [Int: NWListener] = [:]
    private var streams: [Stream: RemotePortPump] = [:]
    private var lastStream = 0

    private struct Stream: Hashable {
        var machine: UUID
        var number: Int
    }

    private var defaults: UserDefaults { AereSettings.shared.defaults }

    /// "Open pages from those machines here": on until the person switches it off.
    var isOn: Bool { defaults.object(forKey: Self.isOnKey) as? Bool ?? true }
    func set(_ on: Bool) {
        defaults.set(on, forKey: Self.isOnKey)
        follow()
        RemoteMachines.shared.changed()
    }

    // MARK: Sites

    private var sites: [Site] {
        if let loaded { return loaded }
        let read = defaults.data(forKey: Self.listKey).flatMap { try? JSONDecoder().decode([Site].self, from: $0) } ?? []
        loaded = read
        return read
    }

    private func save(_ sites: [Site]) {
        loaded = sites
        if sites.isEmpty { defaults.removeObject(forKey: Self.listKey) } else { defaults.set(try? JSONEncoder().encode(sites), forKey: Self.listKey) }
    }

    /// Whose page `url` is. Nil: this Mac's own, or any other site.
    func site(of url: URL?) -> Site? {
        guard let url, let port = RemotePort.local(url) else { return nil }
        return sites.first { $0.localPort == port }
    }

    /// "localhost:3000 on Mac mini", for the address field.
    func shownHost(of url: URL?) -> String? {
        guard let site = site(of: url), let machine = RemoteMachines.shared.machine(site.machine) else { return nil }
        return "localhost:\(site.port) on \(machine.name)"
    }

    enum Answer: Equatable {
        /// Not an address of the kind: it opens as it is.
        case asItIs
        case open(URL)
        /// Why it can't be opened here, in words.
        case problem(String)
    }

    /// What to open here for `url`, written on `machine`.
    func open(_ url: URL, from machine: UUID) async -> Answer {
        guard let port = RemotePort.local(url), let there = RemoteMachines.shared.machine(machine) else { return .asItIs }
        guard isOn else { return .problem("That page is on \(there.name). To see it here, turn on \u{201C}Open their pages here\u{201D} in Settings, Your Machines.") }
        guard RemotePort.allowed.contains(port) else { return .problem("Aere opens pages from \(there.name) only on ports from 1024 up.") }
        guard let link = RemoteMachines.shared.link(machine), link.isOn else { return .problem("\(there.name) isn\u{2019}t connected right now.") }
        guard link.opensPorts else { return .problem("Update Aere on \(there.name) to open its pages here.") }
        guard let localPort = await listen(machine, port), let moved = RemotePort.moved(url, to: localPort) else {
            return .problem("Aere couldn\u{2019}t open that page here. Try again.")
        }
        return .open(moved)
    }

    /// A page of another Mac leads to a second server there by its own address ("http://localhost:8000/login"): the same server,
    /// from here. Nil: `target` is meant as it is.
    func follow(_ target: URL, from current: URL?) -> (() async -> URL?)? {
        guard isOn, let from = site(of: current), let port = RemotePort.local(target), RemotePort.allowed.contains(port), site(of: target) == nil else { return nil }
        return { [weak self] in
            guard let localPort = await self?.listen(from.machine, port) else { return nil }
            return RemotePort.moved(target, to: localPort)
        }
    }

    // MARK: Listening

    private func listen(_ machine: UUID, _ port: Int) async -> Int? {
        if let localPort = sites.first(where: { $0.machine == machine && $0.port == port })?.localPort {
            var isListening = listeners[localPort] != nil
            if !isListening { isListening = await start(localPort) }
            var list = sites
            if isListening {
                if let index = list.firstIndex(where: { $0.localPort == localPort }) { list[index].lastUsed = Date() }
                save(list)
                return localPort
            }
            // Another program has it now. The site gets a new one below.
            list.removeAll { $0.localPort == localPort }
            save(list)
        }
        for candidate in Self.firstPort...Self.lastPort where !sites.contains(where: { $0.localPort == candidate }) && listeners[candidate] == nil {
            // A few taken ones are normal, a hundred mean something else is wrong.
            guard candidate < Self.firstPort + 100 + Self.maxSites else { break }
            guard await start(candidate) else { continue }
            var list = sites
            // Asked for twice at once: the first one's stays.
            if let first = list.first(where: { $0.machine == machine && $0.port == port }) {
                stop(candidate)
                return first.localPort
            }
            while list.count >= Self.maxSites, let oldest = list.min(by: { $0.lastUsed < $1.lastUsed }) {
                stop(oldest.localPort)
                list.removeAll { $0 == oldest }
            }
            list.append(Site(machine: machine, port: port, localPort: candidate, lastUsed: Date()))
            save(list)
            return candidate
        }
        return nil
    }

    private func start(_ port: Int) async -> Bool {
        guard listeners[port] == nil, let number = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }
        let parameters = NWParameters.tcp
        // After a relaunch the system may still hold the port for a moment.
        parameters.allowLocalEndpointReuse = true
        // Only this Mac's own programs reach it. The port stays out of the endpoint (see `AgentLoopbackReceiver.start`).
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters, on: number) else { return false }
        listeners[port] = listener
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                self.accept(connection, on: port)
            }
        }
        let states = AsyncStream<Bool> { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.yield(true); continuation.finish()
                // Another program has the port.
                case .waiting, .failed, .cancelled: continuation.yield(false); continuation.finish()
                default: break
                }
            }
        }
        listener.start(queue: .main)
        var isListening = false
        for await state in states { isListening = state; break }
        if !isListening, listeners[port] === listener { stop(port) }
        return isListening && listeners[port] === listener
    }

    private func stop(_ port: Int) { listeners.removeValue(forKey: port)?.cancel() }

    /// At launch, and when the list of Macs or a switch changed: listens for the tabs that may still be open.
    func follow() {
        let machines = Set(RemoteMachines.shared.list.map(\.id))
        let kept = sites.filter { machines.contains($0.machine) && Date().timeIntervalSince($0.lastUsed) < Self.lifetime }
        if kept != sites { save(kept) }
        let wanted = isOn && AereSettings.shared.agentsEnabled ? Set(kept.map(\.localPort)) : []
        for port in Set(listeners.keys).subtracting(wanted) { stop(port) }
        for port in wanted where listeners[port] == nil { Task { _ = await start(port) } }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection, on localPort: Int) {
        guard isOn, let site = sites.first(where: { $0.localPort == localPort }), streams.count < RemotePort.maxStreams else { return connection.cancel() }
        Task { @MainActor [weak self] in
            let end = Date().addingTimeInterval(Self.patience)
            // The line may be a moment away.
            while Date() < end, let link = RemoteMachines.shared.link(site.machine), !(link.isOn && link.projects != nil), link.mayComeBackSoon {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self else { return connection.cancel() }
            self.connect(connection, to: site)
        }
    }

    private func connect(_ connection: NWConnection, to site: Site) {
        guard let link = RemoteMachines.shared.link(site.machine), link.isOn, link.opensPorts else {
            return RemotePageAnswer.send(.lost, site: site, on: connection, isStarted: false)
        }
        lastStream += 1
        let stream = Stream(machine: site.machine, number: lastStream)
        let pump = RemotePortPump(connection, isOutgoing: false)
        streams[stream] = pump
        pump.onSay = { [weak link] message in link?.say(.port(stream: stream.number, message)) }
        pump.onEnd = { [weak self, weak pump] problem in
            self?.streams[stream] = nil
            if let problem, pump?.hasDelivered == false { RemotePageAnswer.send(problem, site: site, on: connection, isStarted: true) }
        }
        link.say(.port(stream: stream.number, .open(port: site.port)))
        pump.start()
    }

    func hear(_ message: RemotePortMessage, on stream: Int, of machine: UUID) {
        streams[Stream(machine: machine, number: stream)]?.hear(message)
    }

    /// The line to `machine` is gone, and with it everything under way.
    func lineEnded(_ machine: UUID) {
        for (stream, pump) in streams where stream.machine == machine { pump.end(.lost) }
    }

    func resetForTests() {
        for pump in streams.values { pump.end(.lost) }
        streams = [:]
        for port in Array(listeners.keys) { stop(port) }
        loaded = nil
        defaults.removeObject(forKey: Self.listKey)
        defaults.removeObject(forKey: Self.isOnKey)
    }
}

/// The page in the place of one that can't come from the other Mac.
@MainActor
enum RemotePageAnswer {
    static func text(_ problem: RemotePortProblem, site: RemotePages.Site) -> (title: String, detail: String) {
        let name = RemoteMachines.shared.machine(site.machine)?.name ?? "That Mac"
        return switch problem {
        case .nothingThere:
            ("Nothing runs on localhost:\(site.port) on \(name)", "The server there may have stopped. Ask the agent to start it again, then reload.")
        case .refused: ("\(name) doesn\u{2019}t open localhost:\(site.port) for other Macs", "Too many of its pages may be open. Close some, then reload.")
        case .lost: ("\(name) can\u{2019}t be reached", "This page comes from there. Reload when it is connected again.")
        }
    }

    static func send(_ problem: RemotePortProblem, site: RemotePages.Site, on connection: NWConnection, isStarted: Bool) {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let words = text(problem, site: site)
        let page = "<!doctype html><meta charset=\"utf-8\"><meta name=\"color-scheme\" content=\"light dark\"><title>\(escaped(words.title))</title>"
            + "<body style=\"font:16px/1.5 -apple-system,sans-serif;margin:18vh auto;max-width:30em;padding:0 1.5em\">"
            + "<h1 style=\"font-size:22px\">\(escaped(words.title))</h1><p>\(escaped(words.detail))</p></body>"
        let head = "HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        if !isStarted { connection.start(queue: .main) }
        // Its request is taken in first: closing with some of it unread would lose the answer.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) { _, _, _, _ in }
        connection.send(content: Data((head + page).utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
        })
    }
}
