//
//  RemoteLoginOrigin.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Where an SSH login on this Mac comes from, read from the connection its `sshd` holds
//  (what the shell's environment says about it can be made up). An agent here that logs in to its own Mac must not pass for
//  the person at another one.
//

import Darwin
import Foundation

nonisolated enum RemoteLoginOrigin {
    /// The two ends of a TCP connection, as numbers ("192.168.1.4", "fe80::1").
    struct Connection: Equatable, Sendable { var here: String; var there: String }

    /// True: at least one connection, and none from this Mac to itself.
    static func isElsewhere(_ connections: [Connection], own: Set<String> = ownAddresses()) -> Bool {
        !connections.isEmpty && connections.allSatisfy { connection in
            let there = plain(connection.there)
            return there != plain(connection.here) && !there.hasPrefix("127.") && there != "::1" && !own.contains(there)
        }
    }

    /// An IPv4 address written as IPv6 ("::ffff:127.0.0.1") as itself, and without the name of a network port ("fe80::1%en0").
    private static func plain(_ address: String) -> String {
        let bare = address.lowercased().prefix { $0 != "%" }
        return bare.hasPrefix("::ffff:") && bare.contains(".") ? String(bare.dropFirst(7)) : String(bare)
    }

    static func connections(of pid: pid_t) -> [Connection] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / MemoryLayout<proc_fdinfo>.stride + 8)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, Int32(list.count * MemoryLayout<proc_fdinfo>.stride))
        guard filled > 0 else { return [] }
        return list.prefix(Int(filled) / MemoryLayout<proc_fdinfo>.stride).compactMap { item in
            guard item.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, item.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size, info.psi.soi_kind == Int32(SOCKINFO_TCP) else { return nil }
            let ends = info.psi.soi_proto.pri_tcp.tcpsi_ini
            // 1: IPv4 (INI_IPV4).
            if ends.insi_vflag & 1 != 0 {
                return Connection(here: text(ends.insi_laddr.ina_46.i46a_addr4, AF_INET), there: text(ends.insi_faddr.ina_46.i46a_addr4, AF_INET))
            }
            return Connection(here: text(ends.insi_laddr.ina_6, AF_INET6), there: text(ends.insi_faddr.ina_6, AF_INET6))
        }
    }

    private static func text<Address>(_ address: Address, _ family: Int32) -> String {
        var name = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let written = withUnsafeBytes(of: address) { inet_ntop(family, $0.baseAddress, &name, socklen_t(name.count)) != nil }
        guard written else { return "" }
        return String(cString: name)
    }

    /// Every address of this Mac, Tailscale's too.
    static func ownAddresses() -> Set<String> {
        var found: Set<String> = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, [UInt8(AF_INET), UInt8(AF_INET6)].contains(address.pointee.sa_family) else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.insert(plain(String(cString: name)))
        }
        return found
    }
}
