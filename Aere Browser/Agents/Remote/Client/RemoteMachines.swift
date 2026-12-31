//
//  RemoteMachines.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The Macs whose projects are opened from this one (docs/features/your-machines.md):
//  the list, kept in this Mac's own settings and never synced, and the connection to each (`RemoteMachineLink`). With an
//  empty list, or with agents switched off, nothing here runs.
//

import AereAgentKit
import AppKit
import Foundation
import Network

nonisolated struct RemoteMachine: Codable, Equatable, Identifiable, Sendable {
    /// A project as it was the last time that Mac was reached: enough for its row in the sidebar.
    struct KnownProject: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        var icon: String?
    }

    var id = UUID()
    /// "Mac mini": what that Mac calls itself, or what the person renamed it to.
    var name: String
    var isRenamed: Bool?
    /// Its key (`RemoteIdentity.id`): another Mac under the same address isn't it. Nil: never reached.
    var host: String?
    /// What `ssh` gets, as the person typed or picked it. Nil: it was set up with a link.
    var address: String?
    /// Where its `aere` is, when Aere isn't in an Applications folder there.
    var helperPath: String?
    /// Set up with a link: its own key, in the keychain (`RemoteKeyName.ssh`).
    var ownKey: RemoteOwnKeyRoute?
    var projects: [KnownProject]?
    var lastSeen: Date?
    /// Whether its agents may use this Mac's browser (`RemoteGuests.Use`). Nil: the person is asked.
    var browserUse: String?
    /// It has no screen and no app: Aere's program for Linux is there (RemoteLinux.swift).
    var isLinux: Bool?
    /// It is connected directly, without SSH: where it was the last time (`RemoteDirectCenter`).
    var direct: RemoteDirectRoute?
    /// `RemoteMachineKind`, for its icon.
    var kind: String?
    /// Whether the agents here may work on it (`RemoteWorkRule`; an "always" only with `RemoteWorkWord`). Nil: the person is asked.
    var agentWork: String?
    /// The account agents work as there, as that Mac last said. Nil: it lets none in.
    var agentUser: String?
    /// What agents call it (`RemoteWork.aliases`).
    var agentAlias: String?

    var shownKind: RemoteMachineKind { isLinux == true ? .linux : kind.map { RemoteMachineKind(said: $0) } ?? RemoteMachineKind(named: name) }

    /// "mini" or "me@192.168.1.20", for Settings.
    var shownAddress: String { address ?? ownKey?.addresses.first ?? "" }
}

@MainActor
final class RemoteMachines {
    static let shared = RemoteMachines()
    /// The list, a connection's state, or a Mac's projects changed.
    static let didChange = Notification.Name("aere.remoteMachines.didChange")
    static let listKey = "aere.machines.list"

    private(set) var links: [UUID: RemoteMachineLink] = [:]
    private var observers: [NSObjectProtocol] = []
    private var loaded: [RemoteMachine]?
    /// Macs that were set up again: the entry that went, and the one in its place. What shows the old one goes on with the new.
    private(set) var successors: [UUID: UUID] = [:]

    /// Every replaced machine ID whose successor chain leads to `id` (closest predecessor first, cycle-safe).
    func predecessors(of id: UUID) -> [UUID] {
        var found: [UUID] = []
        var frontier = [id]
        var seen: Set<UUID> = [id]
        while !frontier.isEmpty {
            let current = frontier.removeFirst()
            for (old, next) in successors where next == current && seen.insert(old).inserted {
                found.append(old)
                frontier.append(old)
            }
        }
        return found
    }
    /// (Tests) Instead of `ssh`.
    static var pipeOverride: ((RemoteMachine) -> any RemotePipe)?
    /// (Tests) This app is both Macs, with one key.
    static var playsBoth: Bool { pipeOverride != nil }

    private init() {}

    private var defaults: UserDefaults { AereSettings.shared.defaults }

    // MARK: The list

    var list: [RemoteMachine] {
        if let loaded { return loaded }
        let read = defaults.data(forKey: Self.listKey).flatMap { try? JSONDecoder().decode([RemoteMachine].self, from: $0) } ?? []
        loaded = read
        return read
    }

    func machine(_ id: UUID) -> RemoteMachine? { list.first { $0.id == id } }

    private func save(_ list: [RemoteMachine]) {
        loaded = list
        if list.isEmpty { defaults.removeObject(forKey: Self.listKey) } else { defaults.set(try? JSONEncoder().encode(list), forKey: Self.listKey) }
        changed()
    }

    func update(_ id: UUID, _ change: (inout RemoteMachine) -> Void) {
        var list = list
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[index])
        guard list[index] != self.list[index] else { return }
        save(list)
    }

    /// That Mac's person allowed this one too, over a direct line: it is in the list from now on.
    func isMutual(_ host: String, name: String, about: RemoteAbout) {
        let route = about.route?.cleaned, kind = RemoteMachineKind(said: about.kind).rawValue
        if let known = list.first(where: { $0.host == host }), known.direct != nil {
            update(known.id) { $0.direct = route?.keepingTailscale(of: $0.direct) ?? $0.direct; $0.kind = kind }
            return isThere(host)
        }
        // One that was opened over SSH until now goes on this way.
        let old = list.first { $0.host == host }
        var machine = RemoteMachine(name: old?.name ?? name, isRenamed: old?.isRenamed, host: host, projects: old?.projects, lastSeen: old?.lastSeen)
        machine.direct = route ?? RemoteDirectRoute(addresses: [], port: RemoteDirect.ports.lowerBound)
        machine.kind = kind
        add(machine, link: nil)
    }

    /// That Mac has a line to this one now, so it can be reached, whatever kept this one from it before.
    func isThere(_ host: String) {
        for machine in list where machine.host == host && machine.direct != nil { links[machine.id]?.isThere() }
    }

    /// Adds it and keeps the connection that was made for it. One that is here already is replaced: the person set it up again.
    func add(_ machine: RemoteMachine, link: RemoteMachineLink?) {
        let replaced = list.filter { $0.id != machine.id && $0.host != nil && $0.host == machine.host }
        for old in replaced {
            RemotePages.shared.hand(old.id, to: machine.id)
            successors[old.id] = machine.id
        }
        var machine = machine
        if let old = replaced.first {
            if old.isRenamed == true, machine.isRenamed != true { (machine.name, machine.isRenamed) = (old.name, true) }
            machine.projects = machine.projects ?? old.projects
            if machine.direct != nil, machine.address == nil { (machine.address, machine.helperPath) = (old.address, old.helperPath) }
            if machine.agentWork == nil { machine.agentWork = old.agentWork }
            machine.agentAlias = old.agentAlias
        }
        machine.browserUse = machine.browserUse ?? (list.first { $0.id == machine.id } ?? replaced.first)?.browserUse
        let kept = list.filter { old in old.id != machine.id && !replaced.contains { $0.id == old.id } }
        if let link { links[machine.id] = link }
        save(kept + [machine])
        // Last: a page that was open is with the new one by now.
        replaced.forEach(forget)
        follow()
        RemoteGuests.shared.offer(to: machine.id)
    }

    /// Only here: that Mac and its projects stay as they are.
    /// One that is connected directly is connected both ways, so it can't open this one any more either; it is told, if it is there.
    func remove(_ id: UUID) {
        guard let machine = machine(id) else { return }
        machine.host.map(RemoteWorkWord.takeBack)
        if machine.direct != nil, let host = machine.host {
            // Its line stays until that Mac heard it.
            links.removeValue(forKey: id)?.forgetThisMac {}
            RemoteHost.shared.remove(host)
        }
        forget(machine)
        save(list.filter { $0.id != id })
        RemotePages.shared.follow()
    }

    private func forget(_ machine: RemoteMachine) {
        RemoteGuests.shared.end(machine.id)
        links.removeValue(forKey: machine.id)?.close()
        guard machine.ownKey != nil else { return }
        RemoteOwnKeyFiles.remove(machine.id)
        Task { await RemoteMac.keys.remove(RemoteKeyName.ssh(machine.id)) }
    }

    func rename(_ id: UUID, to name: String) {
        let name = RemoteNames.cleaned(name)
        update(id) { $0.name = name; $0.isRenamed = true }
    }

    // MARK: Connections

    func link(_ id: UUID) -> RemoteMachineLink? { links[id] }

    /// Called at launch and when the list or the agents switch changed: a connection for every Mac in the list.
    func follow() {
        guard AereSettings.shared.agentsEnabled, !list.isEmpty else {
            links.values.forEach { $0.close() }
            let hadAny = !links.isEmpty
            links = [:]
            observers.forEach {
                NSWorkspace.shared.notificationCenter.removeObserver($0)
                NotificationCenter.default.removeObserver($0)
            }
            observers = []
            network?.cancel()
            network = nil
            RemotePages.shared.follow()
            if hadAny { changed() }
            return
        }
        observe()
        for machine in list where links[machine.id] == nil {
            // Tests reach no other Mac by themselves.
            guard Self.pipeOverride != nil || machine.direct != nil && RemoteDialer.override != nil
                || !(AereBuildIdentity.isTestProcess || AereLaunchOptions.current.isUITesting) else { continue }
            let link = RemoteMachineLink(machine: machine)
            links[machine.id] = link
            link.connect()
        }
        // After the connections: a page that asks at once waits for its own.
        RemotePages.shared.follow()
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                // Wi-Fi needs a moment after the lid opened.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { RemoteMachines.shared.links.values.forEach { $0.wake() } } }
            },
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    RemoteMachines.shared.links.values.forEach { $0.sleep() }
                    RemoteDirectCenter.shared.closeAll()
                }
            },
            // macOS says nothing when its switch for the local network was turned on, so a Mac's row kept asking for it.
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    for link in RemoteMachines.shared.links.values where link.state == .trouble(.localNetworkOff) { link.connect() }
                }
            },
        ]
        guard !(AereBuildIdentity.isTestProcess || AereLaunchOptions.current.isUITesting) else { return }
        let monitor = NWPathMonitor()
        network = monitor
        monitor.pathUpdateHandler = { path in
            let now = NetworkNow(path)
            MainActor.assumeIsolated { RemoteMachines.shared.networkChanged(to: now) }
        }
        monitor.start(queue: .main)
    }

    /// What of the network matters to a connection: another Wi-Fi, a cable, a VPN that came or went.
    struct NetworkNow: Equatable, Sendable {
        var isThere: Bool
        var ways: [String]
        init(isThere: Bool, ways: [String]) {
            self.isThere = isThere
            self.ways = ways
        }
        nonisolated init(_ path: NWPath) {
            isThere = path.status == .satisfied
            ways = path.availableInterfaces.map(\.name) + path.gateways.map { "\($0)" }
        }
    }
    private var network: NWPathMonitor?
    private var lastNetwork: NetworkNow?

    func networkChanged(to now: NetworkNow) {
        defer { lastNetwork = now }
        // The first is only how it is.
        guard let lastNetwork, lastNetwork != now, now.isThere else { return }
        // Names and addresses need a moment on a new network.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { RemoteMachines.shared.links.values.forEach { $0.networkChanged() } } }
    }

    func changed() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    func endAll() { links.values.forEach { $0.close() } }

    func resetForTests() {
        RemotePages.shared.resetForTests()
        RemoteGuests.shared.resetForTests()
        endAll()
        links = [:]
        successors = [:]
        lastNetwork = nil
        RemotePairing.shared.resetForTests()
        RemoteNearbyFinder.shared.resetForTests()
        RemoteDirectCenter.shared.resetForTests()
        Self.pipeOverride = nil
        // Last: what ended above may have looked at the list, and it is read from the settings then.
        defaults.removeObject(forKey: Self.listKey)
        loaded = nil
        follow()
    }
}

/// The two files `ssh` reads for a Mac that was set up with a link: its key, and that Mac's host key. The lasting copy of
/// the key is in the keychain; the file is there while a connection is made.
enum RemoteOwnKeyFiles {
    private static func folder(_ machine: UUID) -> URL {
        (AereLaunchOptions.current.isUITesting || AereBuildIdentity.isTestProcess ? AereLaunchOptions.current.isolatedStorageRoot
            : FileManager.default.temporaryDirectory)
            .appendingPathComponent("aere-machine-\(machine.uuidString.lowercased())", isDirectory: true)
    }

    /// Nil: they couldn't be written.
    static func write(_ key: RemoteSSHKey, route: RemoteOwnKeyRoute, machine: UUID) -> (key: String, knownHosts: String)? {
        let folder = folder(machine), manager = FileManager.default
        try? manager.removeItem(at: folder)
        guard (try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let keyFile = folder.appendingPathComponent("key").path, hosts = folder.appendingPathComponent("known_hosts").path
        guard manager.createFile(atPath: keyFile, contents: Data(key.privateFile.utf8), attributes: [.posixPermissions: 0o600]),
              manager.createFile(atPath: hosts, contents: Data(route.knownHosts.utf8), attributes: [.posixPermissions: 0o600]) else {
            remove(machine)
            return nil
        }
        return (keyFile, hosts)
    }

    static func remove(_ machine: UUID) { try? FileManager.default.removeItem(at: folder(machine)) }
}
