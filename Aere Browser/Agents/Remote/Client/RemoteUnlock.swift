//
//  RemoteUnlock.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Whoever sits at this Mac may be somebody else than its owner, and another Mac's screen or terminal is as good as
//  sitting at that one too. So before one opens here macOS asks for Touch ID or the login password, on unless the person turns it off
//  (Settings, Your Machines). Once for each Mac, for as long as something of it is open here.
//

import AppKit
import Foundation

@MainActor
enum RemoteUnlock {
    static let key = "aere.machines.asksEachTime"

    static var isOn: Bool { AereSettings.shared.defaults.object(forKey: key) as? Bool ?? true }
    /// Whoever switches it off shows first that this Mac is theirs. `done`: they did, or not.
    static func set(_ on: Bool, done: @escaping @MainActor () -> Void) {
        guard !on, isOn else { return keep(on) }
        Task { @MainActor in
            if await authenticator.authenticate(reason: "open other Macs\u{2019} screens and terminals without asking") == .success { keep(false) }
            done()
        }
    }
    private static func keep(_ on: Bool) { AereSettings.shared.defaults.set(on, forKey: key) }

    private static let authenticator: any PrivateLockAuthenticator = AereLaunchOptions.current.isXCTestHost ? fake : SystemPrivateLockAuthenticator()
    /// (Tests) What answers instead of macOS.
    static let fake = FakePrivateLockAuthenticator()

    /// Pages open now, by machine.
    private static var open: [UUID: Int] = [:]
    /// macOS shows one question at a time: whoever comes meanwhile gets the same answer.
    private static var asked: [UUID: Task<Bool, Never>] = [:]

    /// Whether something of `machine` may open here. Each yes needs its `close(_:)`.
    static func open(_ machine: UUID, name: String) async -> Bool {
        if isOn, open[machine, default: 0] == 0 {
            let question = asked[machine] ?? Task { @MainActor in
                defer { asked[machine] = nil }
                return await authenticator.authenticate(reason: "open \(name) here") == .success
            }
            asked[machine] = question
            guard await question.value else { return false }
        }
        open[machine, default: 0] += 1
        return true
    }

    static func close(_ machine: UUID) {
        guard let count = open[machine] else { return }
        open[machine] = count > 1 ? count - 1 : nil
    }

    static func resetForTests() {
        open = [:]
        asked = [:]
        fake.reset()
    }
}
