//
//  PhoneDirect.swift
//  AerePhoneKit
//
//  (First run, 2026-12-24) A Mac reached without SSH, as two Macs reach each other (docs/features/your-machines.md, "The direct
//  connection"). The phone only ever dials; the line itself is `RemoteDirectLine`, the same one the Macs use.
//

import AereAgentKit
import Foundation

/// A Mac that can be connected now: its Your Machines page is open.
public struct PhoneFoundMac: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var kind: RemoteMachineKind
    /// The short mark of its key (`RemoteDirect.sign`). Two Macs may have one name, never one sign.
    public var sign: String
    /// Where it may be besides this network: its addresses on Tailscale, or all that its code said.
    public var route: RemoteDirectRoute
    /// Its Aere is from before it said whether it is on Tailscale.
    public var isOlder = false
    public var id: String { sign }

    public init(name: String, kind: RemoteMachineKind, sign: String, route: RemoteDirectRoute = RemoteDirectRoute(addresses: [], port: RemoteDirect.ports.lowerBound), isOlder: Bool = false) {
        self.name = name
        self.kind = kind
        self.sign = sign
        self.route = route
        self.isOlder = isOlder
    }

    init(_ nearby: RemoteNearby) {
        self.init(name: nearby.name, kind: RemoteMachineKind(said: nearby.kind), sign: nearby.sign, route: nearby.route, isOlder: nearby.addresses == nil)
    }

    init(_ invite: RemoteDirectInvite) {
        self.init(name: invite.name, kind: RemoteMachineKind(said: invite.kind), sign: invite.sign, route: invite.route)
    }

    /// Why it doesn't answer, most likely.
    func apart(hasTailscale: Bool) -> RemoteWhere.Apart { RemoteWhere.apart(there: isOlder ? nil : route.addresses, hasTailscale: hasTailscale) }
}

/// Where a Mac is looked for, and which one it has to be.
public struct PhoneDirectPlace: Equatable, Sendable {
    public var route: RemoteDirectRoute
    public var sign: String
    /// Its key, once it is known: then it proves that it is the one before this phone says anything.
    public var host: String?

    public init(route: RemoteDirectRoute, sign: String, host: String? = nil) {
        self.route = route
        self.sign = sign
        self.host = host
    }
}

/// What finds the Macs on this network. The tests have their own.
@MainActor
public protocol PhoneLooking: AnyObject {
    /// By name.
    var found: [PhoneFoundMac] { get }
    /// iOS doesn't let the app look (Settings, Local Network).
    var isRefused: Bool { get }
    /// Starts looking, which makes iOS ask the person the first time.
    func start()
    func stop()
    /// The person may have answered iOS or been to Settings, or wants it looked at now.
    func again()
}

/// A direct line as `PhoneLink` uses it.
@MainActor
public final class PhoneDirectPipe: PhonePipe {
    public nonisolated let events: AsyncStream<PhonePipeEvent>
    private nonisolated let say: AsyncStream<PhonePipeEvent>.Continuation
    private var line: RemoteDirectLine?
    private var dialing: Task<Void, Never>?
    private var isOver = false

    /// Starts at once. `dial` gives a line that is open, to the right Mac.
    public init(_ dial: @escaping @MainActor () async -> Result<RemoteDirectLine, RemoteTrouble>) {
        (events, say) = AsyncStream.makeStream(of: PhonePipeEvent.self)
        dialing = Task { [weak self] in
            let answer = await dial()
            guard let self, !isOver else {
                if case .success(let line) = answer { line.close() }
                return
            }
            switch answer {
            case .success(let line): use(line)
            case .failure(let why): end(why)
            }
        }
    }

    private func use(_ line: RemoteDirectLine) {
        self.line = line
        // A long chat arrives in many pieces: the line is alive all the while.
        line.onData = { [weak self] in self?.say.yield(.more) }
        let isUsed = line.use { [weak self] said in
            switch said {
            case .line(let data): self?.say.yield(.line(data))
            case .end: self?.end(.lost)
            }
        }
        guard isUsed, let binding = line.binding else { return end(.lost) }
        say.yield(.opened(binding: binding))
    }

    /// The person pressed Connect here. Before the first line: without it the Mac asks nobody.
    func saysConnect() { line?.say(.connects) }

    /// The Mac proved its key. From now on the line takes whole chats.
    func isProved(by host: String) { line?.peer = host }

    private func end(_ why: RemoteTrouble) {
        guard !isOver else { return }
        isOver = true
        line?.close()
        line = nil
        say.yield(.ended(.other(why)))
        say.finish()
    }

    // `PhoneLink` is the only one that has it, and is on the main actor too.
    public nonisolated func send(_ line: Data) { MainActor.assumeIsolated { self.line?.ask(line) } }

    public nonisolated func close() {
        MainActor.assumeIsolated {
            guard !isOver else { return }
            isOver = true
            dialing?.cancel()
            line?.endUse()
            line?.close()
            line = nil
            say.finish()
        }
    }
}
