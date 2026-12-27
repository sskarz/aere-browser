//
//  HostDevices.swift
//
//  (Linux host, 2026-12-23) Which devices may open this machine's projects: the same two locks as on a Mac
//  (docs/features/your-machines.md). SSH lets the person in; then this program wants the device's own key, allowed once with
//  `aere devices allow` in a terminal here, or by the person's Mac as it sets this machine up over that same SSH.
//
//  There is no Keychain here: the key of this machine is a file that only this person can read. A program that runs as this
//  person can do anything the person can, so this keeps devices apart, not programs on this machine.
//

import AereAgentKit
import Foundation

nonisolated struct HostDevice: Codable, Equatable, Identifiable, Sendable {
    /// Its public key.
    var id: String
    var name: String
    var allowedAt: Date
    var lastSeen: Date?
    /// `RemoteIdentity.voucher(for:)`.
    var voucher: String
}

@MainActor
final class HostDevices {
    static var answerTimeout: TimeInterval = 300
    static var coolDown: TimeInterval = 10
    /// How many handshakes that would end in a question may begin within `triesTime`, as on a Mac (`RemoteHost.mayTry`).
    static let maxTries = 5
    static var triesTime: TimeInterval = 300

    struct Asking {
        weak var connection: HostConnection?
        var device: String
        var name: String
        var code: String
    }

    private(set) var asking: Asking?
    private var refusals = 0
    private var quietUntil = Date.distantPast
    /// When they began (`ProcessInfo.systemUptime`).
    private var tries: [TimeInterval] = []
    private(set) var list: [HostDevice] = []
    /// Presses done, by device: one sent again after the connection dropped is done once.
    var presses: [String: RemotePresses] = [:]
    /// One request at a time for each device, in the order they came.
    var work: [String: Task<Void, Never>] = [:]

    /// This machine's key, made the first time. Nil: the file can't be read or written (never a new key then: the person's Macs
    /// know this machine by the old one).
    lazy var identity: RemoteIdentity? = {
        if FileManager.default.fileExists(atPath: HostFiles.identity.path) {
            return (try? Data(contentsOf: HostFiles.identity)).flatMap { RemoteIdentity(secret: $0) }
        }
        let made = RemoteIdentity()
        return HostFiles.write(made.secret, to: HostFiles.identity) ? made : nil
    }()

    func load() { list = HostFiles.readList(HostDevice.self, HostFiles.devices) }

    private func save() -> Bool {
        if HostFiles.save(list, HostFiles.devices) { return true }
        HostFiles.note("the devices couldn't be saved")
        return false
    }

    func isAllowed(_ device: String) -> Bool { list.contains { $0.id == device } }

    /// "workbox"
    static var machineName: String {
        let name = ProcessInfo.processInfo.hostName
        return RemoteNames.cleaned(name.split(separator: ".").first.map(String.init) ?? name)
    }

    /// It is allowed here and needn't be asked about: its place in `list`.
    private func known(_ device: String) -> Int? {
        list.firstIndex { $0.id == device && identity?.vouched(for: device, $0.voucher) == true }
    }

    /// Nobody else is being asked about, and no Don't Allow was just said.
    private var canAsk: Bool { asking == nil && Date() >= quietUntil }

    /// Before a new device is told this machine's random bytes: from then on it knows the six digits. Only an Allow clears the count. While
    /// nobody could be asked anyway it is told nothing, and that doesn't count.
    func mayTry(_ device: String, on connection: HostConnection) -> Bool {
        guard known(device) == nil else { return true }
        guard canAsk else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        tries.removeAll { now - $0 >= Self.triesTime }
        guard tries.count < Self.maxTries else { return false }
        tries.append(now)
        connection.isCounted = true
        return true
    }

    /// The device proved its key.
    func proved(_ connection: HostConnection, device: String, name: String, code: String) {
        if let index = known(device) {
            list[index].lastSeen = Date()
            list[index].name = name
            _ = save()
            return connection.welcome(device)
        }
        // Not counted: it was removed while the handshake went on.
        guard connection.isCounted, canAsk else { return connection.refuse(.tryLater) }
        asking = Asking(connection: connection, device: device, name: name, code: code)
        connection.wait(code)
        Task {
            try? await Task.sleep(for: .seconds(Self.answerTimeout))
            _ = answer(allow: false, code: code)
        }
    }

    /// The person's answer. `code`: the digits they saw. Returns why it did nothing.
    func answer(allow: Bool, code: String) -> HostRefusal? {
        guard let asking, asking.code == code, let connection = asking.connection else { return .init("That Mac isn't asking any more.") }
        self.asking = nil
        guard allow else {
            quietUntil = Date().addingTimeInterval(min(Self.coolDown * pow(2, Double(min(refusals, 5))), 300))
            refusals += 1
            connection.refuse(.denied)
            return nil
        }
        refusals = 0
        tries = []
        if let problem = add(asking.device, name: asking.name) {
            connection.refuse(.tryLater)
            return problem
        }
        connection.welcome(asking.device)
        return nil
    }

    /// Nil: it may open this machine's projects now.
    func add(_ device: String, name: String) -> HostRefusal? {
        guard Data(base64Encoded: device)?.count == 32 else { return .init("That isn't a device's key.") }
        guard let identity else { return .init("This machine's own key can't be read: \(HostFiles.identity.path)") }
        let before = list
        list.removeAll { $0.id == device }
        list.append(HostDevice(id: device, name: RemoteNames.cleaned(name), allowedAt: Date(), voucher: identity.voucher(for: device)))
        if save() {
            // It may be waiting at its number: that question is answered.
            if let asking, asking.device == device {
                self.asking = nil
                asking.connection?.refuse(.tryLater)
            }
            return nil
        }
        list = before
        return .init("It couldn't be written down on this machine. Is its disk full?")
    }

    /// By its name, or a part of its key. It is disconnected at once and has to ask again.
    func remove(_ named: String, center: HostCenter) -> HostRefusal? {
        let found = list.filter { $0.name.lowercased() == named.lowercased() || (named.count >= 6 && $0.id.hasPrefix(named)) }
        guard let device = found.first else { return .init("There is no device called \(named). `aere devices` lists them.") }
        guard found.count == 1 else { return .init("\(found.count) devices are called \(named). Use the letters after the name.") }
        list.removeAll { $0.id == device.id }
        presses[device.id] = nil
        // Off now in any case.
        for connection in center.connections where connection.device == device.id { connection.end(.removed) }
        return save() ? nil : .init("\(device.name) is off for now, but that couldn't be written down on this machine: after a restart it is allowed again. Is the disk full?")
    }

    func connectionClosed(_ connection: HostConnection) { if asking?.connection === connection { asking = nil } }
}
