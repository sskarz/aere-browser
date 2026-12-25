//
//  RemoteWhere.swift
//  Aere AgentKit
//
//  (Your Machines, simpler, 2026-12-23) Why a machine that was connected doesn't answer, as far as this one can tell from where the two
//  are: so that the person hears "it is asleep" or "you are on another network", not both.
//

#if canImport(Darwin)
import Darwin
#endif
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

    /// Why a machine that was just found, or whose code was scanned, doesn't answer. Nothing says so for sure: the usual reason is a Wi-Fi
    /// that keeps devices apart (guest networks, offices, dorms), and then what helps is Tailscale on both.
    public enum Apart: Equatable, Sendable {
        case offOnBoth, offHere, offThere
        /// Two accounts, say, or it fell asleep.
        case onBoth
        /// Its Aere is from before it could say where it is on Tailscale.
        case older
    }

    /// `there`: its Tailscale addresses (`RemoteNearby.addresses`).
    public static func apart(there: [String]?, hasTailscale: Bool) -> Apart {
        guard let there else { return hasTailscale ? .older : .offOnBoth }
        return switch (there.contains(where: isTailscale), hasTailscale) {
        case (true, true): .onBoth
        case (true, false): .offHere
        case (false, true): .offThere
        case (false, false): .offOnBoth
        }
    }

    #if canImport(Darwin)
    /// This machine's own numbers on Tailscale. Its app makes a tunnel ("utun4") that has one, so this needs no command of Tailscale's,
    /// which a phone doesn't have and a Mac not always.
    public static func ownTailscaleAddresses() -> [String] {
        var found: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), item.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: item.ifa_name).hasPrefix("utun") else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: name)
            if isTailscale(text), !found.contains(text) { found.append(text) }
        }
        return found
    }
    #endif

    /// Tailscale gives out 100.64.0.0 to 100.127.255.255, and names that end in ".ts.net".
    public static func isTailscale(_ address: String) -> Bool {
        if address.hasSuffix(".ts.net") { return true }
        guard let parts = numbers(address) else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// "192.168.1" of "192.168.1.20": what is in one home shares it.
    private static func network(_ address: String) -> String? { numbers(address).map { "\($0[0]).\($0[1]).\($0[2])" } }

    /// As the system writes it. "0100" and "+100" are read as something else where they are dialed.
    private static func numbers(_ address: String) -> [Int]? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false).map { part in UInt8(part).flatMap { String($0) == part ? $0 : nil } }
        return parts.count == 4 && !parts.contains(nil) ? parts.map { Int($0!) } : nil
    }
}
