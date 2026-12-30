//
//  TerminalSource.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Whose terminals a page shows: this Mac's own, or those of another one over the line to it. The page
//  (`TerminalPanel`) is the same for both.
//

import AereAgentKit
import Foundation

@MainActor
protocol TerminalSource: AnyObject {
    /// Nil: terminals open.
    var obstacle: MachineObstacle? { get }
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
    var obstacle: MachineObstacle? { AereSettings.shared.agentsEnabled ? nil : .cannot("Agents are off.") }
    var terminals: [RemoteTerminal] { MacTerminals.shared.list }
    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd? { MacTerminals.shared.open(opening) }
    func ask(done: @escaping (String?) -> Void) { done(nil) }
    func unlock() async -> Bool { true }
    func lock() {}
}

/// Another Mac's.
final class MachineTerminals: TerminalSource {
    private let access: MachineAccess
    init(_ machine: UUID) { access = MachineAccess(machine, .terminal) }

    var obstacle: MachineObstacle? { access.obstacle }
    var terminals: [RemoteTerminal] { access.link?.terminals ?? [] }
    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd? { obstacle == nil ? access.link?.bytes.open(.terminal, opening) : nil }
    func ask(done: @escaping (String?) -> Void) { access.ask(done: done) }
    func unlock() async -> Bool { await access.unlock() }
    func lock() { access.lock() }
}
