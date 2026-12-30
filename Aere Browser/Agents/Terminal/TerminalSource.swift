//
//  TerminalSource.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Whose terminals a page shows: this Mac's own, or those of another one over the line to it. The page
//  (`TerminalPanel`) is the same for both.
//

import AereAgentKit
import Foundation

/// Why there is no terminal to show.
enum TerminalObstacle: Equatable {
    /// The line isn't there yet, or not again.
    case connecting(String)
    /// What is wrong, in words.
    case away(String)
    /// The Aere there can't, or its agents are off.
    case cannot(String)
    /// The person at that Mac has to say yes first. `isAsked`: the question is on its screen.
    case asks(name: String, isAsked: Bool, saidNo: Bool)
    /// Touch ID or the password of this one first.
    case locked(name: String)
}

@MainActor
protocol TerminalSource: AnyObject {
    /// Nil: terminals open.
    var obstacle: TerminalObstacle? { get }
    var terminals: [RemoteTerminal] { get }
    /// Nil: something came in the way.
    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd?
    /// Asks the person at that Mac. `done`: why it couldn't.
    func ask(done: @escaping (String?) -> Void)
    /// Asks for Touch ID; false: it wasn't given.
    func unlock() async -> Bool
    /// The page is away: it is asked for again next time.
    func lock()
}

/// This Mac's.
final class OwnTerminals: TerminalSource {
    var obstacle: TerminalObstacle? { AereSettings.shared.agentsEnabled ? nil : .cannot("Agents are off.") }
    var terminals: [RemoteTerminal] { MacTerminals.shared.list }
    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd? { MacTerminals.shared.open(opening) }
    func ask(done: @escaping (String?) -> Void) { done(nil) }
    func unlock() async -> Bool { true }
    func lock() {}
}

/// Another Mac's.
final class MachineTerminals: TerminalSource {
    let machine: UUID
    private var isUnlocked = false

    init(_ machine: UUID) { self.machine = machine }
    isolated deinit { lock() }

    private var link: RemoteMachineLink? { RemoteMachines.shared.link(machine) }
    private var name: String { RemoteMachines.shared.machine(machine)?.name ?? "that Mac" }

    /// That one has terminals to offer: there is something to press for them.
    static func isOffered(by machine: UUID) -> Bool { RemoteMachines.shared.link(machine)?.grants?.offers(.terminal) == true }

    var obstacle: TerminalObstacle? {
        guard isUnlocked else { return .locked(name: name) }
        guard let link else { return .away("\(name) isn\u{2019}t connected.") }
        switch link.state {
        case .on: if !link.hasLine { return .connecting("Connecting to \(name)\u{2026}") }
        case .connecting: return .connecting("Connecting to \(name)\u{2026}")
        case .waiting, .off: return .away("\(name) isn\u{2019}t connected.")
        case .trouble(let why):
            return .away(RemoteMachines.shared.machine(machine).map { RemoteTroubleText(why, machine: $0).title + "." } ?? "\(name) isn\u{2019}t connected.")
        }
        guard let state = link.grants else { return .connecting("Connecting to \(name)\u{2026}") }
        guard state.offers(.terminal) else { return .cannot("\(name) has no terminal to offer.") }
        return state.grants.terminal ? nil : .asks(name: name, isAsked: state.asking == .terminal, saidNo: state.saidNo == .terminal)
    }

    var terminals: [RemoteTerminal] { link?.terminals ?? [] }

    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd? { obstacle == nil ? link?.bytes.open(.terminal, opening) : nil }

    func ask(done: @escaping (String?) -> Void) {
        guard let link else { return done("\(name) isn\u{2019}t connected.") }
        link.press({ .askGrant(id: $0, .terminal) }, done: done)
    }

    func unlock() async -> Bool {
        guard !isUnlocked else { return true }
        guard await RemoteUnlock.open(machine, name: name) else { return false }
        // Asked for twice at once: one yes, one close.
        if isUnlocked { RemoteUnlock.close(machine) } else { isUnlocked = true }
        return true
    }

    func lock() {
        guard isUnlocked else { return }
        isUnlocked = false
        RemoteUnlock.close(machine)
    }
}
