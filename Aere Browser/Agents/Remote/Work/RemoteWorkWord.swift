//
//  RemoteWorkWord.swift
//  Aere Browser
//
//  (Agents on other machines, 2026-12-29) This Mac's own word that the person said "Always": to agents of the other Macs here, or to its own
//  agents on one of them. The settings are a file that any program of this user can write, an agent's too, and an old one can be put back. So the
//  word is signed, and kept in the Keychain; taken back, there is no copy of it anywhere else.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteWorkWord {
    private static var kept: [String: String] = [:]
    private static var read: Set<String> = []
    /// One after another: what the person said last is what stays.
    private static var last: Task<Void, Never>?

    private static func name(_ host: String) -> String { "agents-always:" + host }

    /// `host`: the id of the Mac that is worked on. False also until the Keychain was read (`read`): then the person is asked.
    static func isAlways(_ host: String) -> Bool { RemoteMac.loadedIdentity?.isWorkVoucher(kept[host], for: host) == true }

    /// `done`: something was found.
    static func read(_ host: String, done: @escaping () -> Void) {
        guard read.insert(host).inserted else { return }
        then {
            guard await RemoteMac.identity() != nil, case .success(let found) = await RemoteMac.keys.secret(name(host)) else {
                read.remove(host)
                return
            }
            guard let found, kept[host] == nil else { return }
            kept[host] = String(decoding: found, as: UTF8.self)
            done()
        }
    }

    /// `done`: it counts now.
    static func give(_ host: String, done: @escaping () -> Void) {
        read.insert(host)
        then {
            guard let voucher = await RemoteMac.identity()?.workVoucher(for: host), await RemoteMac.keys.save(Data(voucher.utf8), as: name(host)) else { return }
            kept[host] = voucher
            done()
        }
    }

    static func takeBack(_ host: String) {
        kept[host] = nil
        read.insert(host)
        then {
            kept[host] = nil
            await RemoteMac.keys.remove(name(host))
        }
    }

    private static func then(_ step: @escaping @MainActor () async -> Void) {
        let before = last
        last = Task { @MainActor in
            await before?.value
            await step()
        }
    }

    static func resetForTests() {
        for host in kept.keys { takeBack(host) }
        read = []
    }
}
