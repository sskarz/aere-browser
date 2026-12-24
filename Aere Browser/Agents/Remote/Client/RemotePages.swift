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
    static let nextPortKey = "aere.machines.nextPagePort"

    /// A site of another Mac and the port it has here.
    struct Site: Codable, Equatable {
        var machine: UUID
        var port: Int
        var localPort: Int
        var lastUsed: Date
    }

    /// Of one Mac. Its oldest that no tab shows goes for a new one; one that wasn't opened for a month isn't listened for any more.
    private static let maxSites = 20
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
        if !on { for pump in streams.values { pump.end(.lost) } }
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

    /// Whose page `url` is. Nil: this Mac's own, or any other site. Also while Aere doesn't have the port: then another program does.
    func site(of url: URL?) -> Site? {
        guard let url, let port = RemotePort.local(url) else { return nil }
        return listeners[port] == nil ? nil : sites.first { $0.localPort == port }
    }

    /// The ports the sites of `machine` have here, as far as Aere has them now.
    func localPorts(of machine: UUID) -> [Int] { sites.filter { $0.machine == machine && listeners[$0.localPort] != nil }.map(\.localPort).sorted() }

    /// Where `target` ("http://localhost:8000/") on the page `current` of another Mac is here. Nil: not such an address, or that
    /// site has no port here yet.
    func address(of target: URL, on current: URL?) -> URL? {
        guard isOn, let from = site(of: current), site(of: target) == nil, let port = RemotePort.local(target),
              let there = sites.first(where: { $0.machine == from.machine && $0.port == port }), listeners[there.localPort] != nil else { return nil }
        return RemotePort.moved(target, to: there.localPort)
    }

    /// The ports whose page is in an open tab.
    private var shownPorts: Set<Int> {
        Set(AereAppController.shared.openWorkspaces.flatMap(\.items.values).compactMap { $0.tab?.state.url.flatMap(RemotePort.local) })
    }

    /// "localhost:3000 on Mac mini", for the address field.
    func shownHost(of url: URL?) -> String? {
        guard let site = site(of: url), let machine = RemoteMachines.shared.machine(site.machine) else { return nil }
        return "localhost:\(site.port) on \(machine.name)"
    }

    /// `text` with the sites of `machine` by the addresses they have there, for an agent of that Mac.
    func asThere(_ text: String, _ machine: UUID) -> String {
        guard text.contains("localhost:43") else { return text }
        return sites.filter { $0.machine == machine }.reduce(text) { $0.replacingOccurrences(of: "localhost:\($1.localPort)", with: "localhost:\($1.port)") }
    }

    /// A tab goes to `url` (reload, Back, a link): a Mac that wasn't there a while ago is asked again now. What the page itself
    /// asks for doesn't, or one that looks for its server every second would keep `ssh` busy.
    func visits(_ url: URL?) {
        guard isOn, let site = site(of: url) else { return }
        RemoteMachines.shared.link(site.machine)?.tryNow()
    }

    /// Why nothing answers at `url`, when it is a tab left from before "Open their pages here" was switched off.
    func whyOff(_ url: URL?) -> (title: String, message: String)? {
        guard !isOn, let port = url.flatMap(RemotePort.local), let site = sites.first(where: { $0.localPort == port }),
              let machine = RemoteMachines.shared.machine(site.machine) else { return nil }
        return ("This page is on \(machine.name)",
                "To see it here, turn on \u{201C}Open their pages here\u{201D} in Settings, Your Machines. Then reload.")
    }

    enum Answer: Equatable {
        /// Not an address of the kind: it opens as it is.
        case asItIs
        case open(URL)
        /// Why it can't be opened here, in words.
        case problem(String)
    }

    /// Whether `url`, written on `machine`, can be opened here; `.open` says so with the address it has there. Nothing is made
    /// ready for it yet.
    func check(_ url: URL, from machine: UUID) -> Answer {
        guard let port = RemotePort.local(url), let there = RemoteMachines.shared.machine(machine) else { return .asItIs }
        guard isOn else { return .problem("That page is on \(there.name). To see it here, turn on \u{201C}Open their pages here\u{201D} in Settings, Your Machines.") }
        guard RemotePort.isOpenToOthers(port) else { return .problem("Aere opens pages from \(there.name) only on ports from 1024 up.") }
        guard let link = RemoteMachines.shared.link(machine), link.isOn else { return .problem("\(there.name) isn\u{2019}t connected right now.") }
        guard link.opensPorts else { return .problem("Update Aere on \(there.name) to open its pages here.") }
        return .open(url)
    }

    /// What to open here for `url`, written on `machine`.
    func open(_ url: URL, from machine: UUID) async -> Answer {
        let answer = check(url, from: machine)
        guard case .open = answer, let port = RemotePort.local(url) else { return answer }
        guard let moved = await moved(url, to: port, of: machine) else { return .problem("Aere couldn\u{2019}t open that page here. Try again.") }
        return .open(moved)
    }

    /// How often a page was sent on without anyone pressing something.
    struct Hops: Equatable {
        var count = 0
        var since = Date()
    }

    enum Following: Equatable {
        case asItIs
        /// `port` of that Mac (`moved`).
        case move(machine: UUID, port: Int, hops: Hops)
        /// It would go round in a circle. The page to show instead.
        case stuck(page: String)
    }

    /// Where a page of another Mac leads by that Mac's own address ("http://localhost:8000/login"): the same server, from here.
    func follow(_ target: URL, from current: URL?, after hops: Hops, isRedirect: Bool) -> Following {
        guard isOn, let from = site(of: current), let port = RemotePort.local(target), RemotePort.isOpenToOthers(port), site(of: target) == nil else { return .asItIs }
        var hops = !isRedirect || Date().timeIntervalSince(hops.since) > 20 ? Hops() : hops
        hops.count += 1
        // A server that takes visits at one fixed address only sends this one away again and again: here it has another.
        // (Once or twice to the same page is usual: it set a cookie.)
        let isSame = port == from.port && RemotePort.moved(target, to: from.localPort) == current
        if isRedirect, hops.count > (isSame ? 3 : 10) {
            return .stuck(page: RemotePageAnswer.page("This site doesn\u{2019}t open from here",
                "It takes visits only at http://localhost:\(port), its address on \(RemoteMachines.shared.machine(from.machine)?.name ?? "that Mac"). Open it there."))
        }
        return .move(machine: from.machine, port: port, hops: hops)
    }

    /// `target`, a site at `port` of `machine`, at the port it has here. It gets one now if it has none.
    func moved(_ target: URL, to port: Int, of machine: UUID) async -> URL? {
        guard let localPort = await listen(machine, port) else { return nil }
        await RemoteGuestShield.shared.sitesChanged(of: machine)
        return RemotePort.moved(target, to: localPort)
    }

    // MARK: Listening

    private func listen(_ machine: UUID, _ port: Int) async -> Int? {
        if let localPort = sites.first(where: { $0.machine == machine && $0.port == port })?.localPort {
            let isListening = await start(localPort)
            var list = sites
            if isListening {
                if let index = list.firstIndex(where: { $0.localPort == localPort }) { list[index].lastUsed = Date() }
                save(list)
                return localPort
            }
            // Another program has it now. The site gets a new one below.
            list.removeAll { $0.localPort == localPort }
            save(list)
            forget(localPort)
        }
        // In turn, so a tab that was left over from another site doesn't find this one at its old address. A few taken ones are
        // normal, a hundred mean something else is wrong.
        let range = RemotePort.pages
        for _ in 0..<100 {
            let next = defaults.integer(forKey: Self.nextPortKey), candidate = range.contains(next) ? next : range.lowerBound
            defaults.set(candidate + 1, forKey: Self.nextPortKey)
            guard !sites.contains(where: { $0.localPort == candidate }), listeners[candidate] == nil, await start(candidate) else { continue }
            var list = sites
            // Asked for twice at once: the first one's stays.
            if let first = list.first(where: { $0.machine == machine && $0.port == port }) {
                stop(candidate)
                return first.localPort
            }
            let shown = shownPorts
            while case let own = list.filter({ $0.machine == machine }), own.count >= Self.maxSites {
                guard let oldest = own.filter({ !shown.contains($0.localPort) }).min(by: { $0.lastUsed < $1.lastUsed }) else {
                    stop(candidate)
                    return nil
                }
                stop(oldest.localPort)
                list.removeAll { $0 == oldest }
                forget(oldest.localPort)
            }
            list.append(Site(machine: machine, port: port, localPort: candidate, lastUsed: Date()))
            save(list)
            return candidate
        }
        return nil
    }

    /// The port will be another site's one day: what an agent was allowed at it isn't for that one.
    private func forget(_ localPort: Int) {
        guard let grants = AgentSafety.shared?.grants else { return }
        Task { for scheme in ["http", "https"] { await grants.forget(origin: "\(scheme)://localhost:\(localPort)") } }
    }

    /// True once Aere has the port, also when it had it already.
    private func start(_ port: Int) async -> Bool {
        if listeners[port] != nil {
            while starting.contains(port) { try? await Task.sleep(for: .milliseconds(20)) }
            return listeners[port] != nil
        }
        guard let number = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }
        let parameters = NWParameters.tcp
        // After a relaunch the system may still hold the port for a moment.
        parameters.allowLocalEndpointReuse = true
        // Only this Mac's own programs reach it. The port stays out of the endpoint (see `AgentLoopbackReceiver.start`).
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters, on: number) else { return false }
        listeners[port] = listener
        starting.insert(port)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                self.accept(connection, on: port)
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listeners[port] === listener else { return }
                switch state {
                case .ready: self.starting.remove(port)
                // Another program has the port, or the system took it back.
                case .waiting, .failed: self.stop(port)
                default: break
                }
            }
        }
        listener.start(queue: .main)
        while starting.contains(port), listeners[port] === listener { try? await Task.sleep(for: .milliseconds(20)) }
        return listeners[port] === listener
    }
    private var starting: Set<Int> = []

    private func stop(_ port: Int) {
        starting.remove(port)
        guard let listener = listeners.removeValue(forKey: port) else { return }
        listener.cancel()
        // Another program may get it: no page of an agent of that Mac reaches it any more.
        guard let machine = sites.first(where: { $0.localPort == port })?.machine else { return }
        Task { await RemoteGuestShield.shared.sitesChanged(of: machine) }
    }

    /// At launch, and when the list of Macs or a switch changed: listens for the tabs that may still be open.
    func follow() {
        let machines = Set(RemoteMachines.shared.list.map(\.id))
        let kept = sites.filter { machines.contains($0.machine) && Date().timeIntervalSince($0.lastUsed) < Self.lifetime }
        if kept != sites {
            let gone = sites.filter { !kept.contains($0) }
            save(kept)
            gone.forEach { forget($0.localPort) }
        }
        for port in Set(listeners.keys).subtracting(wanted) { stop(port) }
        for port in wanted where listeners[port] == nil {
            Task {
                // The system lets go of a port a little after the last listener on it ended.
                for wait in [0, 0.5, 1, 2, 5, 15] {
                    try? await Task.sleep(for: .seconds(wait))
                    guard wanted.contains(port) else { return }
                    if await start(port) {
                        if let machine = sites.first(where: { $0.localPort == port })?.machine { await RemoteGuestShield.shared.sitesChanged(of: machine) }
                        return
                    }
                }
            }
        }
    }

    private var wanted: Set<Int> { isOn && AereSettings.shared.agentsEnabled ? Set(sites.map(\.localPort)) : [] }

    /// The person set the same Mac up again: its tabs stay its own.
    func hand(_ old: UUID, to new: UUID) {
        guard sites.contains(where: { $0.machine == old }) else { return }
        save(sites.map { site in
            var site = site
            if site.machine == old { site.machine = new }
            return site
        })
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection, on localPort: Int) {
        guard isOn, let site = sites.first(where: { $0.localPort == localPort }) else { return connection.cancel() }
        guard streams.count < RemotePort.maxStreams else { return RemotePageAnswer.send(.refused, site: site, on: connection, isStarted: false) }
        Task { @MainActor [weak self] in
            let end = Date().addingTimeInterval(Self.patience)
            // The line may be a moment away.
            while Date() < end, let link = RemoteMachines.shared.link(site.machine), !(link.isOn && link.projects != nil), link.mayComeBackSoon {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self, self.isOn else { return connection.cancel() }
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
        defaults.removeObject(forKey: Self.nextPortKey)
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

    static func page(_ title: String, _ detail: String) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        return "<!doctype html><meta charset=\"utf-8\"><meta name=\"color-scheme\" content=\"light dark\"><title>\(escaped(title))</title>"
            + "<body style=\"font:16px/1.5 -apple-system,sans-serif;margin:18vh auto;max-width:30em;padding:0 1.5em\">"
            + "<h1 style=\"font-size:22px\">\(escaped(title))</h1><p>\(escaped(detail))</p></body>"
    }

    static func send(_ problem: RemotePortProblem, site: RemotePages.Site, on connection: NWConnection, isStarted: Bool) {
        let words = text(problem, site: site), page = page(words.title, words.detail)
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
