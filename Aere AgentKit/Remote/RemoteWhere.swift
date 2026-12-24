//
//  RemoteWhere.swift
//  Aere AgentKit
//
//  (Your Machines, simpler, 2026-12-23) Why a machine that was connected doesn't answer, as far as this one can tell from where the two
//  are: so that the person hears "it is asleep" or "you are on another network", not both.
//

import Foundation

nonisolated public enum RemoteWhere {
    public enum Why: Equatable, Sendable {
        /// This one should reach it from here, so it isn't there.
        case asleep
        /// The two aren't on the same network, and nothing connects them.
        case elsewhere
        /// They aren't on the same network, and Tailscale, which would connect them, is off here.
        case tailscaleOff
    }

    /// `own`: this machine's addresses on its networks.
    public static func why(_ route: RemoteDirectRoute, own: [String], hasTailscale: Bool) -> Why {
        let there = Set(route.addresses.filter { !isTailscale($0) }.compactMap(network)), here = Set(own.compactMap(network))
        // Without an address of one of the two nothing can be said against it.
        if there.isEmpty || here.isEmpty || !there.isDisjoint(with: here) { return .asleep }
        guard route.addresses.contains(where: isTailscale) else { return .elsewhere }
        return hasTailscale ? .asleep : .tailscaleOff
    }

    /// Tailscale gives out 100.64.0.0 to 100.127.255.255, and names that end in ".ts.net".
    public static func isTailscale(_ address: String) -> Bool {
        if address.hasSuffix(".ts.net") { return true }
        guard let parts = numbers(address) else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// "192.168.1" of "192.168.1.20": what is in one home shares it.
    private static func network(_ address: String) -> String? { numbers(address).map { "\($0[0]).\($0[1]).\($0[2])" } }

    private static func numbers(_ address: String) -> [Int]? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return parts.count == 4 && !parts.contains(nil) ? parts.map { Int($0!) } : nil
    }
}
